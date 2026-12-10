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
import calendar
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
class Period:
    orders: int
    revenue: float

    @property
    def aov(self) -> float:
        return self.revenue / self.orders if self.orders else 0.0


@dataclass
class ReportData:
    prev_start: date
    start: date
    end: date
    as_of: date
    cur: Period
    prev: Period
    new_cur: int
    new_prev: int
    buyers: int
    repeat: int
    active_30d: int
    status: list[dict]
    products: list[dict]
    cities: list[dict]
    dow: dict[int, float]
    daily: list[tuple[date, float]]
    mtd: Period | None
    mtd_days: int
    low_stock: list[dict]


def add_months(d: date, n: int) -> date:
    years, month0 = divmod(d.month - 1 + n, 12)
    return date(d.year + years, month0 + 1, 1)


def fetch(dsn: str, start: date) -> ReportData:
    end, prev_start = add_months(start, 1), add_months(start, -1)
    p = {"prev": prev_start, "start": start, "end": end}

    with psycopg.connect(dsn, row_factory=dict_row) as conn, conn.cursor() as cur:

        def rows(sql: str, **extra) -> list[dict]:
            cur.execute(sql, {**p, **extra})
            return cur.fetchall()

        as_of = rows("SELECT max(order_date_wib) AS d FROM analytics.orders")[0]["d"]
        if as_of is None or as_of < start:
            raise SystemExit(f"No orders on or after {start}; nothing to report.")

        def period(a: date, b: date) -> Period:
            r = rows(
                """SELECT coalesce(sum(paid_orders), 0) AS o, coalesce(sum(revenue_idr), 0) AS r
                   FROM analytics.daily_sales
                   WHERE order_date_wib >= %(a)s::date AND order_date_wib < %(b)s::date""",
                a=a,
                b=b,
            )[0]
            return Period(int(r["o"]), float(r["r"]))

        def new_customers(a: date, b: date) -> int:
            return rows(
                """SELECT count(*) AS n FROM analytics.customer_first_order
                   WHERE first_paid_order_date_wib >= %(a)s::date
                     AND first_paid_order_date_wib < %(b)s::date""",
                a=a,
                b=b,
            )[0]["n"]

        loyalty = rows(
            """SELECT count(*) AS buyers,
                      count(*) FILTER (WHERE n >= 2) AS repeat,
                      count(*) FILTER (WHERE last_d >= %(end)s::date - 30) AS active_30d
               FROM (SELECT customer_id, count(*) AS n, max(order_date_wib) AS last_d
                     FROM analytics.orders
                     WHERE is_paid AND order_date_wib < %(end)s::date
                     GROUP BY customer_id) AS c"""
        )[0]

        status = rows(
            """SELECT order_status, count(*) AS orders, sum(total_idr) AS value
               FROM analytics.orders
               WHERE order_date_wib >= %(start)s::date AND order_date_wib < %(end)s::date
               GROUP BY order_status ORDER BY orders DESC"""
        )
        products = rows(
            """SELECT sku,
                      coalesce(sum(quantity) FILTER (WHERE cur), 0) AS units,
                      coalesce(sum(line_total_idr) FILTER (WHERE cur), 0) AS revenue,
                      coalesce(sum(line_total_idr) FILTER (WHERE NOT cur), 0) AS prev_revenue
               FROM (SELECT *, order_date_wib >= %(start)s::date AS cur
                     FROM analytics.order_items
                     WHERE is_paid AND order_date_wib >= %(prev)s::date
                       AND order_date_wib < %(end)s::date) AS i
               GROUP BY sku ORDER BY revenue DESC"""
        )
        cities = rows(
            """SELECT coalesce(c.city, 'Unknown') AS city,
                      coalesce(sum(o.total_idr) FILTER (WHERE o.order_date_wib >= %(start)s::date),
                               0) AS revenue,
                      coalesce(sum(o.total_idr) FILTER (WHERE o.order_date_wib < %(start)s::date),
                               0) AS prev_revenue
               FROM analytics.orders AS o
               INNER JOIN analytics.customer_first_order AS c ON o.customer_id = c.customer_id
               WHERE o.is_paid AND o.order_date_wib >= %(prev)s::date
                 AND o.order_date_wib < %(end)s::date
               GROUP BY 1 ORDER BY revenue DESC"""
        )
        dow = rows(
            """SELECT extract(ISODOW FROM order_date_wib)::int AS dow, avg(revenue_idr) AS avg
               FROM analytics.daily_sales
               WHERE order_date_wib >= %(start)s::date AND order_date_wib < %(end)s::date
               GROUP BY 1"""
        )
        daily = rows(
            """SELECT order_date_wib AS d, revenue_idr AS r FROM analytics.daily_sales
               WHERE order_date_wib >= %(chart)s::date AND order_date_wib < %(end)s::date
               ORDER BY 1""",
            chart=add_months(start, -2),
        )
        low = rows(
            """SELECT s.warehouse_id, s.sku, s.on_hand,
                      coalesce(v.units, 0) / 30.0 AS per_day
               FROM analytics.stock_levels AS s
               LEFT JOIN (SELECT sku, sum(quantity) AS units FROM analytics.order_items
                          WHERE is_paid AND order_date_wib > %(as_of)s::date - 30
                          GROUP BY sku) AS v ON s.sku = v.sku
               WHERE s.is_low_stock ORDER BY s.on_hand""",
            as_of=as_of,
        )

        mtd, mtd_days = None, 0
        if as_of >= end:
            mtd, mtd_days = period(end, as_of + timedelta(days=1)), (as_of - end).days + 1

        return ReportData(
            prev_start=prev_start,
            start=start,
            end=end,
            as_of=as_of,
            cur=period(start, end),
            prev=period(prev_start, start),
            new_cur=new_customers(start, end),
            new_prev=new_customers(prev_start, start),
            buyers=loyalty["buyers"],
            repeat=loyalty["repeat"],
            active_30d=loyalty["active_30d"],
            status=status,
            products=products,
            cities=cities,
            dow={r["dow"]: float(r["avg"]) for r in dow},
            daily=[(r["d"], float(r["r"])) for r in daily],
            mtd=mtd,
            mtd_days=mtd_days,
            low_stock=low,
        )


# --------------------------------------------------------------------------- wording


def change(cur: float, prev: float) -> float | None:
    return None if not prev else (cur - prev) / prev * 100


def pct(p: float | None) -> str:
    return "n/a" if p is None else f"{p:+.1f}%"


def trend(p: float | None) -> str:
    if p is None:
        return "with no earlier month to compare"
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


def vs_prev(row: dict) -> str:
    """Change vs the previous month for a chart label; 'new' if it had no sales then."""
    return pct(change(row["revenue"], row["prev_revenue"])) if row["prev_revenue"] else "new"


def sku_name(sku: str) -> str:
    return SKU_NAMES.get(sku, sku)


def headlines(r: ReportData) -> list[str]:
    m, pm = r.start.strftime("%B"), r.prev_start.strftime("%B")
    out = [
        f"<b>Revenue was {idr(r.cur.revenue)}</b>, {trend(change(r.cur.revenue, r.prev.revenue))}"
        f" on {pm}, from {r.cur.orders:,} paid orders"
        f" ({pct(change(r.cur.orders, r.prev.orders))}). Average order value was"
        f" {idr(r.cur.aov)} ({pct(change(r.cur.aov, r.prev.aov))})."
    ]

    if r.new_cur == 0:
        out.append(
            f"<b>No new customers in {m}.</b> Nobody placed a first paid order this month"
            f" ({pm}: {r.new_prev}). All revenue came from customers we already had."
        )
    else:
        out.append(
            f"<b>{r.new_cur:,} new customers</b> placed their first paid order,"
            f" {trend(change(r.new_cur, r.new_prev))} on {pm} ({r.new_prev:,})."
        )

    if r.buyers:
        repeat_share = r.repeat / r.buyers * 100
        lead = "Loyalty is strong" if repeat_share >= 50 else "Few customers come back"
        out.append(
            f"<b>{lead}:</b> {r.repeat:,} of {r.buyers:,} customers who ever bought"
            f" ({repeat_share:.0f}%) have ordered more than once, and {r.active_30d:,}"
            f" ({r.active_30d / r.buyers * 100:.0f}%) bought in the last 30 days of {m}."
        )

    total_items = sum(float(p["revenue"]) for p in r.products)
    if total_items:
        top = r.products[0]
        top_vs = (
            f"{pct(change(top['revenue'], top['prev_revenue']))} on {pm}"
            if top["prev_revenue"]
            else f"no sales in {pm}"
        )
        share = float(top["revenue"]) / total_items * 100
        line = (
            f"<b>{escape(sku_name(top['sku']))} is the top seller</b> with"
            f" {share:.0f}% of product sales ({idr(top['revenue'])}, {top_vs})."
        )
        if share < 5:
            line += f" Sales are spread thin across {len(r.products):,} products."
        changes = [
            (change(p["revenue"], p["prev_revenue"]), p["sku"])
            for p in r.products[:20]
            if p["prev_revenue"]
        ]
        worst = min(changes, default=None)
        if worst and worst[0] is not None and worst[0] <= -3:
            line += f" {escape(sku_name(worst[1]))} fell the most ({pct(worst[0])})."
        out.append(line)

    by_status = {s["order_status"]: s for s in r.status}
    all_orders = sum(s["orders"] for s in r.status)
    lost = [s for s in r.status if s["order_status"] != "paid"]
    if all_orders and lost:
        lost_orders = sum(s["orders"] for s in lost)
        parts = [
            f"{by_status[k]['orders']:,} {label}"
            for k, label in [
                ("cancelled", "cancelled"),
                ("refunded", "refunded"),
                ("pending", "still pending"),
            ]
            if k in by_status
        ]
        out.append(
            f"<b>{lost_orders / all_orders * 100:.0f}% of orders did not become revenue:</b>"
            f" {', '.join(parts)}, worth {idr(sum(float(s['value']) for s in lost))} together."
        )

    if len(r.dow) >= 2:
        best = max(r.dow, key=r.dow.get)
        worst_day = min(r.dow, key=r.dow.get)
        out.append(
            f"<b>{DAYS[best - 1]} is the strongest day</b> (average {idr(r.dow[best])}),"
            f" {change(r.dow[best], r.dow[worst_day]):.0f}% above {DAYS[worst_day - 1]},"
            " the weakest."
        )

    if r.mtd and r.mtd_days:
        days_in_month = calendar.monthrange(r.end.year, r.end.month)[1]
        pace = r.mtd.revenue / r.mtd_days * days_in_month
        out.append(
            f"<b>{r.end.strftime('%B')} so far:</b> {idr(r.mtd.revenue)} from"
            f" {r.mtd.orders:,} paid orders in the first {r.mtd_days} days. At this pace the"
            f" month ends near {idr(pace)}, {trend(change(pace, r.cur.revenue))} on {m}."
        )
    return out


def days_left(s: dict) -> float:
    per_day = float(s["per_day"])
    return s["on_hand"] / per_day if per_day > 0 else float("inf")


def urgent_stock(r: ReportData) -> list[dict]:
    """Low-stock rows, the ones that run out first at the current sales pace on top."""
    return sorted(r.low_stock, key=lambda s: (days_left(s), -float(s["per_day"])))


def actions(r: ReportData) -> list[str]:
    out = []
    pm = r.prev_start.strftime("%B")
    if r.new_cur == 0 or (r.new_prev and r.new_cur < 0.5 * r.new_prev):
        out.append(
            "<b>Restart customer acquisition.</b> Check Google Ads spend and ROAS in the"
            " weekly sheet and confirm campaigns are live. Without new buyers, revenue can"
            " only grow through the customers we already have."
        )
    rev_p = change(r.cur.revenue, r.prev.revenue)
    if r.buyers and r.repeat / r.buyers >= 0.5 and (rev_p is None or rev_p < 3):
        best = DAYS[max(r.dow, key=r.dow.get) - 1] if r.dow else "peak days"
        out.append(
            "<b>Grow order value with loyal customers.</b> Most buyers already reorder;"
            f" a bundle or reorder reminder sent before {best}s is the quickest lever."
        )
    if r.buyers and r.repeat / r.buyers < 0.10:
        out.append(
            f"<b>Win the second order.</b> Only {r.repeat / r.buyers * 100:.0f}% of customers"
            " ever buy twice, so growth depends on paying for new ones. Test a reorder voucher"
            " sent a few days after delivery and track the repeat rate monthly."
        )
    urgent = urgent_stock(r)
    if urgent:
        top = [
            f"{escape(sku_name(s['sku']))} at {escape(s['warehouse_id'])}"
            f" ({s['on_hand']:,} left, about {float(s['per_day']):.1f} sold a day)"
            for s in urgent[:3]
        ]
        more = " Full list in “Stock to act on now”." if len(urgent) > 3 else ""
        out.append(
            f"<b>Restock {len(urgent):,} low-stock item{'s' if len(urgent) > 1 else ''}.</b>"
            f" Most urgent: {'; '.join(top)}.{more}"
        )
    by_status = {s["order_status"]: s for s in r.status}
    all_orders = sum(s["orders"] for s in r.status) or 1
    pending = by_status.get("pending", {"orders": 0, "value": 0})
    cancelled = by_status.get("cancelled", {"orders": 0, "value": 0})
    if (pending["orders"] + cancelled["orders"]) / all_orders > 0.10:
        out.append(
            f"<b>Recover lost orders.</b> Follow up {pending['orders']} pending orders"
            f" ({idr(pending['value'])}) and find out why {cancelled['orders']} were"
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
    first = r.daily[0][0]
    values = dict(r.daily)
    days = [first + timedelta(days=i) for i in range((r.end - first).days)]
    rev = [values.get(d, 0.0) for d in days]
    avg = [
        sum(rev[max(0, i - 6) : i + 1]) / len(rev[max(0, i - 6) : i + 1]) for i in range(len(rev))
    ]
    # Plot the previous and the report month only; earlier days just warm up the average.
    keep = [i for i, d in enumerate(days) if d >= r.prev_start] or list(range(len(days)))
    days, rev, avg = [days[i] for i in keep], [rev[i] for i in keep], [avg[i] for i in keep]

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
    vals = [r.dow.get(d, 0.0) for d in xs]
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

    def delta(p: float | None, label: str) -> Paragraph:
        if p is None:
            return Paragraph(f"no {label} data", tile_label)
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
        ("Revenue", idr(r.cur.revenue), change(r.cur.revenue, r.prev.revenue)),
        ("Paid orders", f"{r.cur.orders:,}", change(r.cur.orders, r.prev.orders)),
        ("Average order value", idr(r.cur.aov), change(r.cur.aov, r.prev.aov)),
        ("New customers", f"{r.new_cur:,}", change(r.new_cur, r.new_prev)),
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

    prod = [p for p in r.products if float(p["revenue"])][:TOP_N]
    city = [c for c in r.cities if float(c["revenue"])][:TOP_N]
    half = width / 2 - 4
    if prod and city:
        prod_png = chart_hbar(
            [sku_name(p["sku"]) for p in prod],
            [float(p["revenue"]) for p in prod],
            [f"{idr(p['revenue'])}  {vs_prev(p)}" for p in prod],
            3.4,
        )
        city_png = chart_hbar(
            [c["city"] for c in city],
            [float(c["revenue"]) for c in city],
            [f"{idr(c['revenue'])}  {vs_prev(c)}" for c in city],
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

    if r.dow:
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

    all_orders = sum(s["orders"] for s in r.status) or 1
    status_rows = [
        [
            s["order_status"].capitalize(),
            f"{s['orders']:,}",
            f"{s['orders'] / all_orders * 100:.1f}%",
            idr(s["value"]),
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

    urgent = urgent_stock(r)
    if urgent:
        shown = urgent[:STOCK_ROWS]
        stock_rows = [
            [
                escape(s["warehouse_id"]),
                escape(sku_name(s["sku"])),
                f"{s['on_hand']:,}",
                f"{float(s['per_day']):.1f}",
                "out now"
                if s["on_hand"] == 0
                else ("no recent sales" if days_left(s) == float("inf") else f"{days_left(s):.0f}"),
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
