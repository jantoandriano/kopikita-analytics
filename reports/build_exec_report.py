"""Build the monthly executive report (PDF) from the analytics views.

Reads only analytics.* views as the read-only role, so the numbers match Metabase and
METRICS.md. The KPIs, charts and headline sentences are generated from the data. Read the
"Suggested actions" before sending: they are rules of thumb, not decisions.

Usage:
    python reports/build_exec_report.py --month 2026-11
    python reports/build_exec_report.py --month 2026-11 --dsn "$REPORT_DSN" --out reports/out
"""

from __future__ import annotations

import argparse
import io
import os
import sys
from dataclasses import dataclass
from datetime import date, timedelta
from pathlib import Path
from xml.sax.saxutils import escape

import matplotlib
import psycopg
from matplotlib.figure import Figure
from matplotlib.ticker import FuncFormatter
from psycopg.rows import dict_row
from reportlab.lib import colors
from reportlab.lib.pagesizes import A4
from reportlab.lib.styles import ParagraphStyle
from reportlab.lib.units import mm
from reportlab.lib.utils import ImageReader
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.platypus import (
    Image,
    KeepTogether,
    PageBreak,
    Paragraph,
    SimpleDocTemplate,
    Spacer,
    Table,
    TableStyle,
)

ROOT = Path(__file__).resolve().parents[1]
LOCAL_DSN = "postgresql://metabase_ro:localdev@localhost:5432/kopikita"

# Colors: one series hue (blue), text inks, recessive grid. Up/down text always carries a sign.
BLUE = "#257de0"
BLUE_LIGHT = "#b6d5f8"
TEXT = "#191919"
TEXT_2 = "#666666"
GRID = "#e6e6e6"
TILE = "#f4f7fb"
UP = "#006c10"
DOWN = "#c62828"

SKU_NAMES = {
    "ARABICA-GAYO-500": "Arabica Gayo 500 g",
    "ROBUSTA-LAMPUNG-500": "Robusta Lampung 500 g",
    "KOPI-SUSU-250": "Kopi Susu 250 g",
    "KOPI-HITAM-250": "Kopi Hitam 250 g",
    "COLD-BREW-1L": "Cold Brew 1 L",
    "DRIP-BAG-10": "Drip Bag (10 pack)",
}
TOP_N = 8  # bars per chart; the rest is left out
STOCK_ROWS = 15  # rows in the stock table
DAYS = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]


# --------------------------------------------------------------------------- data


@dataclass
class ReportData:
    prev_start: date
    start: date
    end: date
    as_of: date
    kpi: dict  # exec_kpis_monthly, the report month
    kpi_prev: dict | None  # exec_kpis_monthly, the month before (None for the first month)
    health: dict  # customer_health_monthly, as of the month's last day
    status: list[dict]  # order_status_monthly
    products: list[dict]  # product_sales_monthly, best seller first
    cities: list[dict]  # revenue_drivers_monthly city rows, biggest first
    weekdays: dict[int, dict]  # weekday_sales_monthly by ISO weekday (1 = Monday)
    daily: list[dict]  # daily_revenue_trend, previous and report month
    pace: dict | None  # revenue_drivers_monthly, the month in progress right after the report month
    low_stock: list[dict]  # stock_outlook, low-stock rows, the ones that run out first on top


def add_months(d: date, n: int) -> date:
    years, month0 = divmod(d.month - 1 + n, 12)
    return date(d.year + years, month0 + 1, 1)


def num(x) -> float | None:
    """Database numbers (Decimal) as float; None stays None."""
    return None if x is None else float(x)


def fetch(dsn: str, start: date) -> ReportData:
    """Every number comes from an analytics view; these queries only select and filter, so the
    report shows the same numbers as Metabase and any other BI tool (docs/bi_tools.md)."""
    end, prev_start = add_months(start, 1), add_months(start, -1)
    p = {"prev": prev_start, "start": start, "end": end}

    with psycopg.connect(dsn, row_factory=dict_row) as conn, conn.cursor() as cur:

        def rows(sql: str) -> list[dict]:
            cur.execute(sql, p)
            return cur.fetchall()

        kpis = {
            r["month_start"]: r
            for r in rows(
                """SELECT * FROM analytics.exec_kpis_monthly
                   WHERE month_start IN (%(prev)s, %(start)s)"""
            )
        }
        if start not in kpis:
            raise SystemExit(
                f"{start:%Y-%m} is not a complete month with sales, so there is nothing to report."
            )

        as_of = rows("SELECT max(order_date_wib) AS d FROM analytics.orders")[0]["d"]
        pace = rows(
            """SELECT revenue_idr, paid_orders, days_elapsed, projected_revenue_idr,
                      projected_growth_pct
               FROM analytics.revenue_drivers_monthly
               WHERE is_company_total AND NOT is_complete_month AND month_start = %(end)s"""
        )
        return ReportData(
            prev_start=prev_start,
            start=start,
            end=end,
            as_of=as_of,
            kpi=kpis[start],
            kpi_prev=kpis.get(prev_start),
            health=rows(
                """SELECT * FROM analytics.customer_health_monthly
                   WHERE month_start = %(start)s"""
            )[0],
            status=rows(
                """SELECT order_status, orders, value_idr, share_pct
                   FROM analytics.order_status_monthly
                   WHERE month_start = %(start)s
                   ORDER BY orders DESC"""
            ),
            products=rows(
                """SELECT sku, units, revenue_idr, prev_revenue_idr, revenue_change_pct,
                          revenue_share_pct
                   FROM analytics.product_sales_monthly
                   WHERE month_start = %(start)s
                   ORDER BY revenue_idr DESC, sku"""
            ),
            cities=rows(
                """SELECT city, revenue_idr, prev_revenue_idr, revenue_growth_pct
                   FROM analytics.revenue_drivers_monthly
                   WHERE NOT is_company_total AND month_start = %(start)s
                   ORDER BY revenue_idr DESC, city"""
            ),
            weekdays={
                r["iso_weekday"]: r
                for r in rows(
                    """SELECT iso_weekday, avg_daily_revenue_idr, pct_above_weakest_day
                       FROM analytics.weekday_sales_monthly
                       WHERE month_start = %(start)s"""
                )
            },
            daily=rows(
                """SELECT order_date_wib, revenue_idr, revenue_7d_avg_idr
                   FROM analytics.daily_revenue_trend
                   WHERE order_date_wib >= %(prev)s AND order_date_wib < %(end)s
                   ORDER BY order_date_wib"""
            ),
            pace=pace[0] if pace else None,
            low_stock=rows(
                """SELECT warehouse_id, sku, on_hand, units_per_day, days_left
                   FROM analytics.stock_outlook
                   WHERE is_low_stock
                   ORDER BY days_left NULLS LAST, units_per_day DESC, warehouse_id, sku"""
            ),
        )


# --------------------------------------------------------------------------- wording


def pct(p) -> str:
    return "n/a" if p is None else f"{float(p):+.1f}%"


def trend(p) -> str:
    if p is None:
        return "with no earlier month to compare"
    p = float(p)
    if abs(p) < 1:
        return f"flat ({p:+.1f}%)"
    return f"{'up' if p > 0 else 'down'} {abs(p):.1f}%"


def idr(x: float) -> str:
    x = float(x)
    if abs(x) >= 1e9:
        return f"IDR {x / 1e9:,.2f}B"
    if abs(x) >= 1e6:
        return f"IDR {x / 1e6:,.1f}M"
    if abs(x) >= 1e3:
        return f"IDR {x / 1e3:,.0f}k"
    return f"IDR {x:,.0f}"


def vs_prev(row: dict, change_col: str) -> str:
    """Change vs the previous month for a chart label; 'new' if it had no sales then."""
    return pct(row[change_col]) if row["prev_revenue_idr"] else "new"


def sku_name(sku: str) -> str:
    return SKU_NAMES.get(sku, sku)


def headlines(r: ReportData) -> list[str]:
    m, pm = r.start.strftime("%B"), r.prev_start.strftime("%B")
    k, h = r.kpi, r.health
    out = [
        f"<b>Revenue was {idr(k['revenue_idr'])}</b>, {trend(k['revenue_change_pct'])}"
        f" on {pm}, from {k['paid_orders']:,} paid orders"
        f" ({pct(k['paid_orders_change_pct'])}). Average order value was"
        f" {idr(k['aov_idr'])} ({pct(k['aov_change_pct'])})."
    ]

    new_prev = r.kpi_prev["new_customers"] if r.kpi_prev else 0
    if k["new_customers"] == 0:
        out.append(
            f"<b>No new customers in {m}.</b> Nobody placed a first paid order this month"
            f" ({pm}: {new_prev}). All revenue came from customers we already had."
        )
    else:
        out.append(
            f"<b>{k['new_customers']:,} new customers</b> placed their first paid order,"
            f" {trend(k['new_customers_change_pct'])} on {pm} ({new_prev:,})."
        )

    if h["paying_customers_to_date"]:
        lead = "Loyalty is strong" if h["repeat_rate_pct"] >= 50 else "Few customers come back"
        out.append(
            f"<b>{lead}:</b> {h['repeat_customers_to_date']:,} of"
            f" {h['paying_customers_to_date']:,} customers who ever bought"
            f" ({h['repeat_rate_pct']:.0f}%) have ordered more than once, and"
            f" {h['active_customers_30d']:,} ({h['active_share_pct']:.0f}%) bought in the last"
            f" 30 days of {m}."
        )

    if r.products and r.products[0]["revenue_idr"]:
        top = r.products[0]
        top_vs = (
            f"{pct(top['revenue_change_pct'])} on {pm}"
            if top["prev_revenue_idr"]
            else f"no sales in {pm}"
        )
        line = (
            f"<b>{escape(sku_name(top['sku']))} is the top seller</b> with"
            f" {top['revenue_share_pct']:.0f}% of product sales ({idr(top['revenue_idr'])},"
            f" {top_vs})."
        )
        if top["revenue_share_pct"] < 5:
            line += f" Sales are spread thin across {len(r.products):,} products."
        changes = [
            (p["revenue_change_pct"], p["sku"])
            for p in r.products[:20]
            if p["revenue_change_pct"] is not None
        ]
        worst = min(changes, default=None)
        if worst and worst[0] <= -3:
            line += f" {escape(sku_name(worst[1]))} fell the most ({pct(worst[0])})."
        out.append(line)

    by_status = {s["order_status"]: s for s in r.status}
    lost = [s for s in r.status if s["order_status"] != "paid"]
    if lost:
        parts = [
            f"{by_status[key]['orders']:,} {label}"
            for key, label in [
                ("cancelled", "cancelled"),
                ("refunded", "refunded"),
                ("pending", "still pending"),
            ]
            if key in by_status
        ]
        out.append(
            f"<b>{k['not_paid_pct']:.0f}% of orders did not become revenue:</b>"
            f" {', '.join(parts)}, worth {idr(sum(s['value_idr'] for s in lost))} together."
        )

    if len(r.weekdays) >= 2:
        best = max(r.weekdays.values(), key=lambda w: w["avg_daily_revenue_idr"])
        weakest = min(r.weekdays.values(), key=lambda w: w["avg_daily_revenue_idr"])
        if best["pct_above_weakest_day"] is not None:
            out.append(
                f"<b>{DAYS[best['iso_weekday'] - 1]} is the strongest day</b> (average"
                f" {idr(best['avg_daily_revenue_idr'])}), {best['pct_above_weakest_day']:.0f}%"
                f" above {DAYS[weakest['iso_weekday'] - 1]}, the weakest."
            )

    if r.pace:
        out.append(
            f"<b>{r.end.strftime('%B')} so far:</b> {idr(r.pace['revenue_idr'])} from"
            f" {r.pace['paid_orders']:,} paid orders in the first {r.pace['days_elapsed']} days."
            f" At this pace the month ends near {idr(r.pace['projected_revenue_idr'])},"
            f" {trend(r.pace['projected_growth_pct'])} on {m}."
        )
    return out


def actions(r: ReportData) -> list[str]:
    out = []
    pm = r.prev_start.strftime("%B")
    k, h = r.kpi, r.health
    new_change = num(k["new_customers_change_pct"])
    if k["new_customers"] == 0 or (new_change is not None and new_change < -50):
        out.append(
            "<b>Restart customer acquisition.</b> Check Google Ads spend and ROAS in the"
            " weekly sheet and confirm campaigns are live. Without new buyers, revenue can"
            " only grow through the customers we already have."
        )
    repeat_rate = num(h["repeat_rate_pct"])
    rev_change = num(k["revenue_change_pct"])
    if repeat_rate is not None and repeat_rate >= 50 and (rev_change is None or rev_change < 3):
        strongest = max(r.weekdays.values(), key=lambda w: w["avg_daily_revenue_idr"], default=None)
        best = DAYS[strongest["iso_weekday"] - 1] if strongest else "peak day"
        out.append(
            "<b>Grow order value with loyal customers.</b> Most buyers already reorder;"
            f" a bundle or reorder reminder sent before {best}s is the quickest lever."
        )
    if repeat_rate is not None and repeat_rate < 10:
        out.append(
            f"<b>Win the second order.</b> Only {repeat_rate:.0f}% of customers"
            " ever buy twice, so growth depends on paying for new ones. Test a reorder voucher"
            " sent a few days after delivery and track the repeat rate monthly."
        )
    if r.low_stock:
        top = [
            f"{escape(sku_name(s['sku']))} at {escape(s['warehouse_id'])}"
            f" ({s['on_hand']:,} left, about {s['units_per_day']:.1f} sold a day)"
            for s in r.low_stock[:3]
        ]
        more = " Full list in “Stock to act on now”." if len(r.low_stock) > 3 else ""
        out.append(
            f"<b>Restock {len(r.low_stock):,} low-stock"
            f" item{'s' if len(r.low_stock) > 1 else ''}.</b>"
            f" Most urgent: {'; '.join(top)}.{more}"
        )
    by_status = {s["order_status"]: s for s in r.status}
    pending = by_status.get("pending", {"orders": 0, "value_idr": 0})
    cancelled = by_status.get("cancelled", {"orders": 0})
    if (num(k["pending_or_cancelled_pct"]) or 0) > 10:
        out.append(
            f"<b>Recover lost orders.</b> Follow up {pending['orders']} pending orders"
            f" ({idr(pending['value_idr'])}) and find out why {cancelled['orders']} were"
            " cancelled: payment failure, stock-outs and change of mind need different fixes."
        )
    if not out:
        out.append(f"No action flags this month; performance is in line with {pm}.")
    return out


# --------------------------------------------------------------------------- charts


def setup_fonts() -> tuple[str, str]:
    fonts = Path(os.environ.get("WINDIR", "C:/Windows")) / "Fonts"
    regular, bold = fonts / "segoeui.ttf", fonts / "segoeuib.ttf"
    if regular.exists() and bold.exists():
        pdfmetrics.registerFont(TTFont("Body", str(regular)))
        pdfmetrics.registerFont(TTFont("Body-Bold", str(bold)))
        pdfmetrics.registerFontFamily(
            "Body", normal="Body", bold="Body-Bold", italic="Body", boldItalic="Body-Bold"
        )
        matplotlib.rcParams["font.family"] = ["Segoe UI", "DejaVu Sans"]
        return "Body", "Body-Bold"
    matplotlib.rcParams["font.family"] = ["DejaVu Sans"]
    return "Helvetica", "Helvetica-Bold"


def axes(width_in: float, height_in: float):
    fig = Figure(figsize=(width_in, height_in), dpi=220)
    ax = fig.add_subplot()
    for side in ("top", "right", "left"):
        ax.spines[side].set_visible(False)
    ax.spines["bottom"].set_color(GRID)
    ax.tick_params(colors=TEXT_2, labelsize=8, length=0)
    return fig, ax


def png(fig: Figure) -> bytes:
    buf = io.BytesIO()
    fig.savefig(buf, format="png", bbox_inches="tight", facecolor="white")
    return buf.getvalue()


def millions(x: float, _pos=None) -> str:
    return f"{x / 1e6:,.0f}M" if x else "0"


def chart_daily(r: ReportData) -> bytes:
    # Every calendar day of the previous and the report month; the view fills days without sales
    # with zero and computes the 7-day average.
    days = [d["order_date_wib"] for d in r.daily]
    rev = [float(d["revenue_idr"]) for d in r.daily]
    avg = [float(d["revenue_7d_avg_idr"]) for d in r.daily]

    fig, ax = axes(6.9, 2.4)
    ax.bar(days, rev, width=0.8, color=BLUE_LIGHT, label="Daily revenue", zorder=2)
    ax.plot(days, avg, color=BLUE, linewidth=1.6, label="7-day average", zorder=3)
    ax.yaxis.set_major_formatter(FuncFormatter(millions))
    ax.grid(axis="y", color=GRID, linewidth=0.6, zorder=0)
    month_starts = [d for d in days if d.day == 1]
    ax.set_xticks(month_starts, [d.strftime("%b %Y") for d in month_starts])
    for d in month_starts:
        ax.axvline(d - timedelta(hours=12), color="#bdbdbd", linewidth=0.6, zorder=1)
    ax.annotate(
        f"{avg[-1] / 1e6:.1f}M",
        (days[-1], avg[-1]),
        xytext=(6, 0),
        textcoords="offset points",
        va="center",
        fontsize=8,
        color=TEXT,
    )
    ax.set_xlim(days[0] - timedelta(days=1), days[-1] + timedelta(days=4))
    ax.legend(
        loc="lower left",
        bbox_to_anchor=(0, 1.0),
        frameon=False,
        fontsize=8,
        ncols=2,
        labelcolor=TEXT_2,
    )
    return png(fig)


def chart_hbar(labels: list[str], values: list[float], notes: list[str], width_in: float) -> bytes:
    fig, ax = axes(width_in, 0.42 * len(labels) + 0.3)
    ys = range(len(labels))
    ax.barh(ys, values, height=0.62, color=BLUE, zorder=2)
    ax.set_yticks(ys, labels)
    ax.invert_yaxis()
    ax.set_xticks([])
    ax.spines["bottom"].set_visible(False)
    ax.set_xlim(0, max(values) * 1.55)
    for y, v, note in zip(ys, values, notes, strict=True):
        ax.text(v, y, f"  {note}", va="center", fontsize=8, color=TEXT)
    ax.tick_params(axis="y", labelsize=8.5, labelcolor=TEXT)
    return png(fig)


def chart_dow(r: ReportData) -> bytes:
    fig, ax = axes(6.9, 1.9)
    xs = list(range(1, 8))
    vals = [float(r.weekdays[d]["avg_daily_revenue_idr"]) if d in r.weekdays else 0.0 for d in xs]
    ax.bar(xs, vals, width=0.62, color=BLUE, zorder=2)
    ax.set_xticks(xs, [d[:3] for d in DAYS])
    ax.yaxis.set_major_formatter(FuncFormatter(millions))
    ax.grid(axis="y", color=GRID, linewidth=0.6, zorder=0)
    for d in {max(xs, key=lambda i: vals[i - 1]), min(xs, key=lambda i: vals[i - 1])}:
        ax.annotate(
            f"{vals[d - 1] / 1e6:.1f}M",
            (d, vals[d - 1]),
            xytext=(0, 3),
            textcoords="offset points",
            ha="center",
            fontsize=8,
            color=TEXT,
        )
    return png(fig)


# --------------------------------------------------------------------------- PDF


def build_pdf(r: ReportData, path: Path) -> None:
    body, bold = setup_fonts()
    width = A4[0] - 36 * mm

    def style(name: str, **kw) -> ParagraphStyle:
        base = {"fontName": body, "fontSize": 9.5, "leading": 13.5, "textColor": TEXT}
        return ParagraphStyle(name, **{**base, **kw})

    eyebrow = style("eyebrow", fontName=bold, fontSize=9, textColor=BLUE, leading=12)
    title = style("title", fontName=bold, fontSize=24, leading=28)
    meta = style("meta", fontSize=8.5, textColor=TEXT_2, leading=12)
    h2 = style("h2", fontName=bold, fontSize=13, leading=17, spaceBefore=12, spaceAfter=5)
    bullet = style("bullet", leftIndent=12, bulletIndent=0, spaceAfter=5)
    small = style("small", fontSize=8, textColor=TEXT_2, leading=11)
    tile_label = style("tl", fontSize=8, textColor=TEXT_2, leading=10)
    tile_value = style("tv", fontName=bold, fontSize=17, leading=21)
    cell = style("cell", fontSize=8.5, leading=11)
    cell_r = style("cellr", fontSize=8.5, leading=11, alignment=2)
    cell_h = style("cellh", fontName=bold, fontSize=8.5, leading=11)
    cell_hr = style("cellhr", fontName=bold, fontSize=8.5, leading=11, alignment=2)

    def image(data: bytes, w: float) -> Image:
        iw, ih = ImageReader(io.BytesIO(data)).getSize()
        return Image(io.BytesIO(data), width=w, height=w * ih / iw)

    def delta(p, label: str) -> Paragraph:
        if p is None:
            return Paragraph(f"no {label} data", tile_label)
        p = float(p)
        color = TEXT_2 if abs(p) < 1 else (UP if p > 0 else DOWN)
        return Paragraph(f'<font color="{color}">{p:+.1f}%</font> vs {label}', tile_label)

    def table(header: list[str], data: list[list[str]], col_widths: list[float]) -> Table:
        right = [i for i, h in enumerate(header) if h.endswith(" ")]
        head = [
            Paragraph(h.strip(), cell_hr if i in right else cell_h) for i, h in enumerate(header)
        ]
        body_rows = [
            [Paragraph(v, cell_r if i in right else cell) for i, v in enumerate(row)]
            for row in data
        ]
        t = Table([head, *body_rows], colWidths=col_widths)
        t.setStyle(
            TableStyle(
                [
                    ("LINEBELOW", (0, 0), (-1, 0), 0.8, colors.HexColor(TEXT_2)),
                    ("LINEBELOW", (0, 1), (-1, -1), 0.4, colors.HexColor(GRID)),
                    ("TOPPADDING", (0, 0), (-1, -1), 4),
                    ("BOTTOMPADDING", (0, 0), (-1, -1), 4),
                    ("VALIGN", (0, 0), (-1, -1), "MIDDLE"),
                ]
            )
        )
        return t

    m, pm = r.start.strftime("%B %Y"), r.prev_start.strftime("%b")
    story: list = [
        Paragraph("KOPIKITA · MONTHLY EXECUTIVE REPORT", eyebrow),
        Paragraph(m, title),
        Paragraph(
            f"Data through {r.as_of.day} {r.as_of.strftime('%B %Y')} (WIB) · Source: analytics"
            " views on"
            " the read replica, the same numbers as Metabase · Definitions follow METRICS.md",
            meta,
        ),
        Spacer(1, 10),
    ]

    tiles = [
        ("Revenue", idr(r.kpi["revenue_idr"]), r.kpi["revenue_change_pct"]),
        ("Paid orders", f"{r.kpi['paid_orders']:,}", r.kpi["paid_orders_change_pct"]),
        ("Average order value", idr(r.kpi["aov_idr"]), r.kpi["aov_change_pct"]),
        ("New customers", f"{r.kpi['new_customers']:,}", r.kpi["new_customers_change_pct"]),
    ]
    tile_row = [
        [Paragraph(label, tile_label), Paragraph(value, tile_value), delta(p, pm)]
        for label, value, p in tiles
    ]
    tile_table = Table([tile_row], colWidths=[width / 4] * 4)
    tile_table.setStyle(
        TableStyle(
            [
                ("BACKGROUND", (0, 0), (-1, -1), colors.HexColor(TILE)),
                ("LINEAFTER", (0, 0), (-2, -1), 6, colors.white),
                ("TOPPADDING", (0, 0), (-1, -1), 8),
                ("BOTTOMPADDING", (0, 0), (-1, -1), 9),
                ("LEFTPADDING", (0, 0), (-1, -1), 10),
                ("VALIGN", (0, 0), (-1, -1), "TOP"),
            ]
        )
    )
    story += [tile_table, Spacer(1, 4)]

    story.append(Paragraph("Headlines", h2))
    story += [Paragraph(h, bullet, bulletText="•") for h in headlines(r)]
    story.append(Paragraph("Suggested actions", h2))
    story += [Paragraph(a, bullet, bulletText="•") for a in actions(r)]
    story.append(
        Paragraph(
            "Suggested actions are generated from the numbers as a starting point for"
            " discussion. The analyst reviews them before this report is sent.",
            small,
        )
    )

    story.append(PageBreak())
    if r.daily:
        story += [
            Paragraph("Revenue trend", h2),
            Paragraph(
                "Daily revenue from paid orders, with the 7-day average to smooth out weekdays.",
                small,
            ),
            Spacer(1, 4),
            image(chart_daily(r), width),
        ]

    prod = [p for p in r.products if p["revenue_idr"]][:TOP_N]
    city = [c for c in r.cities if c["revenue_idr"]][:TOP_N]
    half = width / 2 - 4
    if prod and city:
        prod_png = chart_hbar(
            [sku_name(p["sku"]) for p in prod],
            [float(p["revenue_idr"]) for p in prod],
            [f"{idr(p['revenue_idr'])}  {vs_prev(p, 'revenue_change_pct')}" for p in prod],
            3.4,
        )
        city_png = chart_hbar(
            [c["city"] for c in city],
            [float(c["revenue_idr"]) for c in city],
            [f"{idr(c['revenue_idr'])}  {vs_prev(c, 'revenue_growth_pct')}" for c in city],
            3.4,
        )
        pair = Table(
            [
                [Paragraph("Revenue by product", h2), Paragraph("Revenue by customer city", h2)],
                [
                    Paragraph(f"{m}, top {TOP_N}, with the change vs {pm}.", small),
                    Paragraph(f"{m}, top {TOP_N} cities on the customer's account.", small),
                ],
                [image(prod_png, half), image(city_png, half)],
            ],
            colWidths=[width / 2, width / 2],
        )
        pair.setStyle(
            TableStyle(
                [
                    ("VALIGN", (0, 0), (-1, -1), "TOP"),
                    ("LEFTPADDING", (0, 0), (-1, -1), 0),
                    ("RIGHTPADDING", (0, 0), (-1, -1), 4),
                ]
            )
        )
        story.append(pair)

    if r.weekdays:
        story.append(
            KeepTogether(
                [
                    Paragraph("When customers buy", h2),
                    Paragraph(f"Average daily revenue by weekday, {m}.", small),
                    Spacer(1, 4),
                    image(chart_dow(r), width),
                ]
            )
        )

    status_rows = [
        [
            s["order_status"].capitalize(),
            f"{s['orders']:,}",
            f"{s['share_pct']:.1f}%",
            idr(s["value_idr"]),
        ]
        for s in r.status
    ]
    story.append(
        KeepTogether(
            [
                Paragraph("Where orders end up", h2),
                Paragraph(
                    f"Every order created in {m} by its status today. Only paid orders count"
                    " as revenue.",
                    small,
                ),
                Spacer(1, 4),
                table(
                    ["Status", "Orders ", "Share ", "Order value "],
                    status_rows,
                    [width * 0.4, width * 0.2, width * 0.2, width * 0.2],
                ),
            ]
        )
    )

    urgent = r.low_stock
    if urgent:
        shown = urgent[:STOCK_ROWS]
        stock_rows = [
            [
                escape(s["warehouse_id"]),
                escape(sku_name(s["sku"])),
                f"{s['on_hand']:,}",
                f"{s['units_per_day']:.1f}",
                "out now"
                if s["on_hand"] == 0
                else ("no recent sales" if s["days_left"] is None else f"{s['days_left']:.0f}"),
            ]
            for s in shown
        ]
        scope = (
            f" Showing the {len(shown)} most urgent of {len(urgent):,}; the full list is the"
            " “Low stock now” question in Metabase."
            if len(urgent) > len(shown)
            else ""
        )
        story.append(
            KeepTogether(
                [
                    Paragraph("Stock to act on now", h2),
                    Paragraph(
                        "Items below the low-stock line of 20 units, those that run out first"
                        " on top. Sales per day is the last 30 days across all warehouses." + scope,
                        small,
                    ),
                    Spacer(1, 4),
                    table(
                        ["Warehouse", "Product", "Units left ", "Sold per day ", "Days left "],
                        stock_rows,
                        [width * 0.14, width * 0.44, width * 0.14, width * 0.14, width * 0.14],
                    ),
                ]
            )
        )

    story.append(
        KeepTogether(
            [
                Paragraph("How to read this report", h2),
                Paragraph(
                    "<b>Revenue</b> is the total of paid orders by the day they were created,"
                    " in WIB, including tax and excluding shipping. <b>New customer</b>: first"
                    " paid order falls in the month. <b>Active</b>: a paid order in the last 30"
                    " days. <b>Repeat</b>: two or more paid orders ever.",
                    small,
                ),
                Spacer(1, 3),
                Paragraph(
                    "<b>Known limits:</b> partial refunds are made in Midtrans and are not"
                    " deducted here; finance reconciles them monthly. Ad spend and ROAS are in"
                    " the weekly Google Sheet, not in this report. Order statuses are as of"
                    " today, so pending orders may still turn into revenue.",
                    small,
                ),
            ]
        )
    )

    def footer(canvas, doc) -> None:
        canvas.saveState()
        canvas.setFont(body, 7.5)
        canvas.setFillColor(colors.HexColor(TEXT_2))
        canvas.drawString(18 * mm, 10 * mm, f"KopiKita · Executive report · {m} · Internal")
        canvas.drawRightString(A4[0] - 18 * mm, 10 * mm, f"Page {doc.page}")
        canvas.restoreState()

    path.parent.mkdir(parents=True, exist_ok=True)
    doc = SimpleDocTemplate(
        str(path),
        pagesize=A4,
        leftMargin=18 * mm,
        rightMargin=18 * mm,
        topMargin=16 * mm,
        bottomMargin=18 * mm,
        title=f"KopiKita executive report, {m}",
        author="KopiKita Analytics",
    )
    doc.build(story, onFirstPage=footer, onLaterPages=footer)


def main() -> int:
    last_month = add_months(date.today().replace(day=1), -1)
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--month", default=last_month.strftime("%Y-%m"), help="YYYY-MM")
    parser.add_argument("--dsn", default=os.environ.get("REPORT_DSN", LOCAL_DSN))
    parser.add_argument("--out", default=str(ROOT / "reports/out"))
    args = parser.parse_args()

    data = fetch(args.dsn, date.fromisoformat(f"{args.month}-01"))
    path = Path(args.out) / f"kopikita_exec_report_{args.month}.pdf"
    build_pdf(data, path)
    print(f"wrote {path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
