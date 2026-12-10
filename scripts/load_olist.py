"""Load the public Olist e-commerce dataset into the LOCAL app schema, as realistic test data.

Replaces the dummy rows in public.customers, orders, order_items and stock_levels. Views and
the read-only role are untouched. CI keeps using db/dev_seed.sql.

Dataset: https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce (CC BY-NC-SA 4.0).
Download and extract it to a folder outside this repo, then:

    python scripts/load_olist.py D:/datasets/olist

Mapping (KopiKita is a pretend Indonesian company, so some fields are translated):
- One customer per customer_unique_id. Email is fake; phone and address stay empty.
- Brazilian state -> an Indonesian city (STATE_TO_CITY below).
- delivered/shipped/invoiced/approved -> paid, created/processing -> pending,
  canceled/unavailable -> cancelled. Olist has no refunds.
- Prices BRL -> IDR at --brl-to-idr, rounded to Rp 100. Shipping (freight) is excluded,
  as in METRICS.md. order total = sum of its items.
- Orders from --from to --to are kept and shifted (Olist is sparse before 2017 and fades out
  from 22 Aug 2018 as collection stopped, which would look like a sales collapse). They move
  forward by whole weeks so the newest order lands in the current week. Weekdays stay real.
  Olist local times are treated as WIB.
- Stock is SYNTHETIC (Olist has none): the best sellers across three warehouses.

To go back to the small dummy data: python scripts/load_olist.py --restore-dummy
"""

from __future__ import annotations

import argparse
import csv
import random
import sys
from collections import Counter, defaultdict
from datetime import date, datetime, timedelta, timezone
from pathlib import Path

import psycopg
from psycopg.conninfo import conninfo_to_dict

ROOT = Path(__file__).resolve().parents[1]
LOCAL_ADMIN_DSN = "postgresql://app:localdev@localhost:5432/kopikita"
WIB = timezone(timedelta(hours=7))

STATUS = {
    "delivered": "paid",
    "shipped": "paid",
    "invoiced": "paid",
    "approved": "paid",
    "created": "pending",
    "processing": "pending",
    "canceled": "cancelled",
    "unavailable": "cancelled",
}
STATE_TO_CITY = {
    "SP": "Jakarta",
    "RJ": "Surabaya",
    "MG": "Bandung",
    "RS": "Medan",
    "PR": "Semarang",
    "SC": "Yogyakarta",
    "BA": "Makassar",
    "DF": "Denpasar",
    "ES": "Malang",
    "GO": "Palembang",
    "PE": "Balikpapan",
    "CE": "Pekanbaru",
}
OTHER_CITY = "Other cities"
WAREHOUSES = ["JKT-1", "SBY-1", "BDG-1"]
FILES = {
    "customers": "olist_customers_dataset.csv",
    "orders": "olist_orders_dataset.csv",
    "items": "olist_order_items_dataset.csv",
    "products": "olist_products_dataset.csv",
    "categories": "product_category_name_translation.csv",
}


def read_csv(folder: Path, key: str) -> list[dict]:
    path = folder / FILES[key]
    if not path.exists():
        raise SystemExit(f"Missing {path.name} in {folder}. Extract the whole Kaggle zip there.")
    with path.open(encoding="utf-8-sig", newline="") as f:
        return list(csv.DictReader(f))


def parse_ts(value: str) -> datetime | None:
    return datetime.strptime(value, "%Y-%m-%d %H:%M:%S") if value else None


def ensure_local(dsn: str, allow_remote: bool) -> None:
    host = conninfo_to_dict(dsn).get("host", "localhost")
    if host not in {"localhost", "127.0.0.1", "::1"} and not allow_remote:
        raise SystemExit(f"Refusing to replace data on {host!r}. This loader is for local work.")


def build(folder: Path, brl_to_idr: float, start: date, stop: date, end_day: date):
    customers_raw = {r["customer_id"]: r for r in read_csv(folder, "customers")}
    english = {
        r["product_category_name"]: r["product_category_name_english"]
        for r in read_csv(folder, "categories")
    }
    category = {r["product_id"]: r["product_category_name"] for r in read_csv(folder, "products")}

    orders = [
        o
        for o in read_csv(folder, "orders")
        if o["order_purchase_timestamp"]
        and start <= parse_ts(o["order_purchase_timestamp"]).date() <= stop
        and o["customer_id"] in customers_raw
    ]
    orders.sort(key=lambda o: o["order_purchase_timestamp"])
    last_day = parse_ts(orders[-1]["order_purchase_timestamp"]).date()
    shift = timedelta(days=(end_day - last_day).days // 7 * 7)
    now = datetime.now(WIB)

    def shifted(value: str) -> datetime | None:
        ts = parse_ts(value)
        return None if ts is None else min((ts + shift).replace(tzinfo=WIB), now)

    # Customers: one per real person, numbered by their first order.
    person_id: dict[str, int] = {}
    customers = []
    for o in orders:
        raw = customers_raw[o["customer_id"]]
        uid = raw["customer_unique_id"]
        if uid not in person_id:
            person_id[uid] = len(person_id) + 1
            first = shifted(o["order_purchase_timestamp"])
            city = STATE_TO_CITY.get(raw["customer_state"], OTHER_CITY)
            customers.append(
                (
                    person_id[uid],
                    f"customer{person_id[uid]}@example.com",
                    None,
                    None,
                    city,
                    first,
                    first,
                )
            )

    # Items: one row per (order, product) with a quantity, prices in IDR.
    order_ids = {o["order_id"] for o in orders}
    lines: dict[tuple[str, str], list[float]] = defaultdict(list)
    for it in read_csv(folder, "items"):
        if it["order_id"] in order_ids:
            lines[(it["order_id"], it["product_id"])].append(float(it["price"]))

    def sku(product_id: str) -> str:
        cat = english.get(category.get(product_id, ""), "") or "uncategorized"
        return f"{cat.upper()}-{product_id[:6].upper()}"

    def idr(brl: float) -> int:
        return int(round(brl * brl_to_idr, -2))

    order_num = {o["order_id"]: i for i, o in enumerate(orders, start=1)}
    items, totals = [], Counter()
    for item_id, ((oid, pid), prices) in enumerate(sorted(lines.items()), start=1):
        unit = idr(sum(prices) / len(prices))
        items.append((item_id, order_num[oid], sku(pid), len(prices), unit, None))
        totals[oid] += unit * len(prices)

    order_rows = []
    for o in orders:
        created = shifted(o["order_purchase_timestamp"])
        updated = max(
            filter(
                None,
                [created]
                + [
                    shifted(o[k])
                    for k in (
                        "order_approved_at",
                        "order_delivered_carrier_date",
                        "order_delivered_customer_date",
                    )
                ],
            ),
        )
        order_rows.append(
            (
                order_num[o["order_id"]],
                person_id[customers_raw[o["customer_id"]]["customer_unique_id"]],
                STATUS.get(o["order_status"], "pending"),
                totals[o["order_id"]],
                created,
                updated,
            )
        )

    items = [(*row[:5], order_rows[row[1] - 1][5]) for row in items]
    stock = synthetic_stock(items, order_rows, now)
    return customers, order_rows, items, stock, shift


def synthetic_stock(items, order_rows, now: datetime, top: int = 40):
    """Best sellers of the last 30 days, spread over warehouses, some deliberately low."""
    rng = random.Random(42)
    since = now - timedelta(days=30)
    paid_recent = {o[0] for o in order_rows if o[2] == "paid" and o[4] >= since}
    sold = Counter()
    for _, order_id, sku, qty, _, _ in items:
        if order_id in paid_recent:
            sold[sku] += qty
    rows = []
    for sku, units in sold.most_common(top):
        for wh in rng.sample(WAREHOUSES, rng.randint(1, 3)):
            # Mostly healthy stock, a few items close to running out.
            days_of_cover = rng.choices([1, 3, 7, 30, 60, 90, 120], weights=[1, 1, 1, 4, 4, 4, 3])[
                0
            ]
            rows.append((wh, sku, max(0, round(units / 30 * days_of_cover)), now))
    return rows


def load(dsn: str, customers, orders, items, stock) -> None:
    with psycopg.connect(dsn) as conn, conn.cursor() as cur:
        cur.execute("TRUNCATE order_items, orders, customers, stock_levels RESTART IDENTITY")
        for table, cols, rows in [
            (
                "customers",
                "id, email, phone, address_line, city, created_at, updated_at",
                customers,
            ),
            ("orders", "id, customer_id, status, total_idr, created_at, updated_at", orders),
            ("order_items", "id, order_id, sku, quantity, price_idr, updated_at", items),
            ("stock_levels", "warehouse_id, sku, on_hand, updated_at", stock),
        ]:
            with cur.copy(f"COPY {table} ({cols}) FROM STDIN") as copy:
                for row in rows:
                    copy.write_row(row)
        for table in ("customers", "orders", "order_items"):
            cur.execute(
                f"SELECT setval(pg_get_serial_sequence('{table}', 'id'),"
                f" (SELECT coalesce(max(id), 1) FROM {table}))"
            )
        cur.execute("ANALYZE customers, orders, order_items, stock_levels")


def restore_dummy(dsn: str) -> None:
    with psycopg.connect(dsn) as conn, conn.cursor() as cur:
        cur.execute("TRUNCATE order_items, orders, customers, stock_levels RESTART IDENTITY")
        cur.execute((ROOT / "db/dev_seed.sql").read_text(encoding="utf-8"))
    print("restored the dummy data from db/dev_seed.sql")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("folder", nargs="?", help="folder with the extracted Olist CSV files")
    parser.add_argument("--dsn", default=LOCAL_ADMIN_DSN, help="admin DSN of the LOCAL database")
    parser.add_argument("--brl-to-idr", type=float, default=3000.0)
    parser.add_argument("--from", dest="start", default="2017-01-01")
    parser.add_argument("--to", dest="stop", default="2018-08-21")
    parser.add_argument("--restore-dummy", action="store_true", help="put db/dev_seed.sql back")
    parser.add_argument("--allow-remote", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()

    ensure_local(args.dsn, args.allow_remote)
    if args.restore_dummy:
        restore_dummy(args.dsn)
        return 0
    if not args.folder:
        parser.error("give the folder with the Olist CSV files, or --restore-dummy")

    end_day = datetime.now(WIB).date() - timedelta(days=1)
    customers, orders, items, stock, shift = build(
        Path(args.folder),
        args.brl_to_idr,
        date.fromisoformat(args.start),
        date.fromisoformat(args.stop),
        end_day,
    )
    load(args.dsn, customers, orders, items, stock)

    statuses = Counter(o[2] for o in orders)
    print(
        f"dates shifted by {shift.days} days; orders now run {orders[0][4]:%Y-%m-%d}"
        f" to {orders[-1][4]:%Y-%m-%d} (WIB)"
    )
    print(
        f"customers {len(customers):,}  orders {len(orders):,}  order lines {len(items):,}"
        f"  stock rows {len(stock):,}"
    )
    print("statuses " + ", ".join(f"{k} {v:,}" for k, v in statuses.most_common()))
    return 0


if __name__ == "__main__":
    sys.exit(main())
