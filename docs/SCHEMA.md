# Database schema

The structure of the KopiKita app database as this repo sees it: the raw app tables, the `analytics` views built on them, how they relate, and the rules for querying them. Written so a person or an AI assistant can write correct SQL without opening the database.

Source of truth: [`db/dev_seed.sql`](../db/dev_seed.sql) (app tables, mirrors the app's migrations), [`db/views/`](../db/views/) (views: `01_staging.sql`, `02_metrics.sql`, `03_serving.sql`) and [`METRICS.md`](../METRICS.md) (metric definitions). If this file disagrees with them, they win; update this file.

## Rules for writing queries (read first)

1. **Query `analytics.*` only.** Saved questions, reports and ad-hoc SQL read the views. The `public` tables are listed here so you understand the views; the `metabase_ro` role cannot read them (`permission denied`), and CI fails any file in `queries/` that mentions `public.`.
2. **Revenue means paid orders only.** Filter `is_paid` (or read `analytics.daily_sales`, which already does). Never sum `total_idr` over all orders.
3. **Group by WIB dates.** Use `order_date_wib`, never `ordered_at::date` (that is UTC and shifts orders made between 00:00 and 07:00 WIB to the previous day).
4. **Money is IDR, whole rupiah,** type `numeric`, including tax, excluding shipping.
5. **No personal data.** Email, phone and address exist only in `public.customers` and are deliberately absent from every view. Do not add them to a view.
6. **Read-only, 60 s limit.** Queries run on a read replica as `metabase_ro`, inside read-only transactions with a 60-second statement timeout. Always filter by date on large views.
7. **A new number needs a view, not clever SQL in a question.** Add the metric to `METRICS.md`, then a view in `db/views/`, then the query.
8. **Relative dates are columns, not maths.** "Last 30 days" is `days_ago <= 30` (0 = today in WIB), "last 12 months" is `months_ago <= 12` (0 = this month), last month is `is_last_complete_month`. Questions in `queries/` must not use `now()`, `interval`, `::` or `AT TIME ZONE` (a test enforces it), so they move to a warehouse unchanged.

## Entity-relationship diagram

```mermaid
erDiagram
    customers ||--o{ orders : "places (orders.customer_id)"
    orders ||--|{ order_items : "contains (order_items.order_id)"
    order_items }o..o{ stock_levels : "same sku (text match, no FK)"

    customers {
        bigint id PK
        text email "PII"
        text phone "PII, nullable"
        text address_line "PII, nullable"
        text city "nullable"
        timestamptz created_at "sign-up time, UTC"
        timestamptz updated_at
    }
    orders {
        bigint id PK
        bigint customer_id FK
        text status "pending | paid | refunded | cancelled"
        numeric total_idr "order total, IDR"
        timestamptz created_at "order time, UTC"
        timestamptz updated_at "last status change"
    }
    order_items {
        bigint id PK
        bigint order_id FK
        text sku
        int quantity
        numeric price_idr "unit price, IDR"
        timestamptz updated_at
    }
    stock_levels {
        text warehouse_id PK
        text sku PK
        int on_hand "units now"
        timestamptz updated_at
    }
```

Solid lines are enforced foreign keys. The dotted line is a soft relation: `sku` is free text in both tables, and there is no `products` table.

## View lineage

```mermaid
flowchart LR
    subgraph public ["public (raw app tables, blocked for metabase_ro)"]
        C[customers]
        O[orders]
        I[order_items]
        S[stock_levels]
    end
    subgraph analytics ["analytics (what queries read)"]
        AO[orders]
        AC[customers]
        AI[order_items]
        DS[daily_sales]
        CF[customer_first_order]
        OD[order_outcomes_daily]
        MS[monthly_sales_by_city]
        RD[revenue_drivers_monthly]
        SL[stock_levels]
    end
    AO --> MS
    AC --> MS
    MS --> RD
    CF --> CS[customer_segments]
    AO --> CS
    RD --> SV[serving views]
    OD --> SV
    CS --> SV
    CF --> SV
    O --> AO
    I --> AI
    AO --> AI
    AO --> DS
    C --> AC
    AC --> CF
    AO --> CF
    AO --> OD
    AC --> OD
    S --> SL
```

`analytics.orders` is the root: it decides what "paid" means and which WIB day an order belongs to. Every other order-based view inherits those two rules from it.

The views come in three layers, one file each: **staging** (`orders`, `customers`, `order_items`, `stock_levels`: the only views that read `public.*`), **metrics** (the views from `METRICS.md`) and **serving** (final numbers per dashboard). A view reads its own layer or lower ones only.

## Raw app tables (`public`)

Owned by the app team and changed by their migrations. For local row counts and value examples, see [Local test data](#local-test-data).

### `public.customers` — one row per customer account

| Column | Type | Null | Meaning |
| --- | --- | --- | --- |
| `id` | bigint | no | Primary key |
| `email` | text | no | **Personal data.** Not exposed in any view |
| `phone` | text | yes | **Personal data.** Not exposed |
| `address_line` | text | yes | **Personal data.** Not exposed |
| `city` | text | yes | City on the account, e.g. `Jakarta`, `Bandung`. Not the shipping city of each order |
| `created_at` | timestamptz | no | Sign-up time (UTC) |
| `updated_at` | timestamptz | no | Last profile change |

### `public.orders` — one row per order

| Column | Type | Null | Meaning |
| --- | --- | --- | --- |
| `id` | bigint | no | Primary key |
| `customer_id` | bigint | no | FK → `customers.id` |
| `status` | text | no | `CHECK` in `pending`, `paid`, `refunded`, `cancelled`. **Overwritten in place**; there is no status history |
| `total_idr` | numeric(14,0) | no | Order total in IDR, incl. tax, excl. shipping. Not enforced to equal the sum of its items |
| `created_at` | timestamptz | no | When the order was placed (UTC). Revenue is dated by this, not by payment time |
| `updated_at` | timestamptz | no | Last change, usually the last status change |

### `public.order_items` — one row per product line in an order

| Column | Type | Null | Meaning |
| --- | --- | --- | --- |
| `id` | bigint | no | Primary key |
| `order_id` | bigint | no | FK → `orders.id`. Has no date of its own; it takes the order's date |
| `sku` | text | no | Product code, e.g. `ARABICA-GAYO-500` (dummy) or `TELEPHONY-E7CC48` (Olist). No FK |
| `quantity` | int | no | Units on this line |
| `price_idr` | numeric(14,0) | no | Unit price at the time of the order |
| `updated_at` | timestamptz | no | Last change |

### `public.stock_levels` — one row per SKU per warehouse, current state only

| Column | Type | Null | Meaning |
| --- | --- | --- | --- |
| `warehouse_id` | text | no | PK part 1, e.g. `JKT-1`, `BDG-1`, `SBY-1` |
| `sku` | text | no | PK part 2. Same codes as `order_items.sku`, no FK |
| `on_hand` | int | no | Units in the warehouse now. Overwritten; no history |
| `updated_at` | timestamptz | no | Last stock update |

## Analytics views (`analytics`) — what queries read

All views are plain (not materialized): they always show current data from the replica.

### `analytics.orders` — one row per order

The base of every revenue number.

| Column | Type | From | Meaning |
| --- | --- | --- | --- |
| `order_id` | bigint | `orders.id` | Order key |
| `customer_id` | bigint | `orders.customer_id` | Join to `customer_first_order.customer_id` |
| `order_status` | text | `orders.status` | Current status |
| `is_paid` | boolean | `status = 'paid'` | **The** paid flag. Refunded, cancelled and pending are not paid |
| `total_idr` | numeric | `orders.total_idr` | Order value |
| `ordered_at` | timestamptz | `orders.created_at` | Exact time (UTC). Use for ordering, not for grouping by day |
| `order_date_wib` | date | `created_at` in Asia/Jakarta | **Use this for every date filter and group-by** |
| `updated_at` | timestamptz | `orders.updated_at` | Last status change |
| `days_ago` | int | today (WIB) − `order_date_wib` | `0` today, `1` yesterday. Filter "last 30 days" as `days_ago <= 30` |

### `analytics.customers` — one row per customer account, no personal data

| Column | Type | From | Meaning |
| --- | --- | --- | --- |
| `customer_id` | bigint | `customers.id` | Customer key |
| `city` | text | `customers.city` | Account city (nullable) |
| `signup_date_wib` | date | `created_at` in Asia/Jakarta | Sign-up day in WIB |

A staging view: metric views read customers through it. For customer metrics use `customer_first_order`.

### `analytics.order_items` — one row per order line, with its order's date and paid flag

| Column | Type | Meaning |
| --- | --- | --- |
| `order_item_id` | bigint | Line key |
| `order_id` | bigint | Join to `analytics.orders.order_id` |
| `order_date_wib` | date | Copied from the order |
| `is_paid` | boolean | Copied from the order. Filter on it for units sold |
| `sku` | text | Product code |
| `quantity` | int | Units |
| `price_idr` | numeric | Unit price |
| `line_total_idr` | numeric | `quantity * price_idr` |
| `days_ago` | int | Copied from the order |

### `analytics.daily_sales` — one row per WIB day **that has at least one paid order**

| Column | Type | Meaning |
| --- | --- | --- |
| `order_date_wib` | date | The day |
| `paid_orders` | bigint | Count of paid orders |
| `revenue_idr` | numeric | Sum of `total_idr` of paid orders. **The** revenue number |
| `aov_idr` | numeric | `revenue_idr / paid_orders`, rounded to whole rupiah |
| `days_ago` | int | Today (WIB) minus the day |

Days with no paid orders have no row. For a continuous chart, join to `generate_series` of dates. For AOV over a period, compute `sum(revenue_idr) / sum(paid_orders)`; do not average the daily `aov_idr`.

### `analytics.customer_first_order` — one row per customer (including those who never paid)

| Column | Type | Meaning |
| --- | --- | --- |
| `customer_id` | bigint | Customer key |
| `city` | text | Account city |
| `signup_date_wib` | date | Sign-up day in WIB |
| `first_paid_order_date_wib` | date | Day of the first paid order. `NULL` if they never paid. Drives **New customer** |
| `last_paid_order_date_wib` | date | Day of the latest paid order, as of now. `NULL` if never paid |
| `paid_orders` | bigint | Paid orders ever. `0` if never paid. `>= 2` means **Repeat customer** |
| `first_paid_week_start` | date | Monday of the first paid order's week. `NULL` if never paid |
| `days_since_first_order` | int | Today (WIB) minus `first_paid_order_date_wib`. `NULL` if never paid |

`last_paid_order_date_wib` and `paid_orders` describe today, not a past month. For "active as of the end of October", count from `analytics.orders` with a date filter instead.

### `analytics.order_outcomes_daily` — one row per WIB day and account city that has at least one order

| Column | Type | Meaning |
| --- | --- | --- |
| `order_date_wib` | date | Day the orders were created |
| `city` | text | Customer's account city (nullable) |
| `orders_created` | bigint | All orders created that day, any status |
| `paid_orders` | bigint | Of those, now `paid` |
| `pending_orders` | bigint | Of those, now `pending` |
| `cancelled_orders` | bigint | Of those, now `cancelled`. Drives **Cancellation rate** |
| `refunded_orders` | bigint | Of those, now `refunded` |
| `cancelled_value_idr` | numeric | Sum of `total_idr` of the cancelled orders |

Status is current, not as of that day: recent days still change as pending orders get paid or cancelled. For a rate over a period, divide sums (`sum(cancelled_orders) / sum(orders_created)`); do not average daily rates.

### `analytics.monthly_sales_by_city` — one row per WIB month and account city with at least one paid order

| Column | Type | Meaning |
| --- | --- | --- |
| `month_start` | date | First day of the WIB month |
| `city` | text | Customer's account city (nullable) |
| `paying_customers` | bigint | Distinct customers with a paid order that month. **Paying customers** |
| `paid_orders` | bigint | Paid orders |
| `revenue_idr` | numeric | Revenue (paid orders only) |

A customer has one city, so summing `paying_customers` over cities gives the company count. Summing it over months does not (a customer can buy in several months).

### `analytics.revenue_drivers_monthly` — one row per month for the company and for each city

Revenue = paying customers × orders per customer × AOV, and how much of the change versus the previous month each driver explains. See **Revenue drivers** in [METRICS.md](../METRICS.md).

| Column | Type | Meaning |
| --- | --- | --- |
| `month_start` | date | First day of the WIB month. Every month from the first sale on, including months without sales |
| `city` | text | City, `Unknown` for customers without one, or `All cities` for the company row |
| `is_company_total` | boolean | True on the `All cities` row |
| `is_complete_month` | boolean | False for the current month |
| `paying_customers`, `paid_orders`, `revenue_idr` | | As in `monthly_sales_by_city`; `0` in a month without sales |
| `orders_per_customer` | numeric | `paid_orders / paying_customers`, 3 decimals |
| `aov_idr` | numeric | `revenue_idr / paid_orders`, whole rupiah |
| `prev_revenue_idr` | numeric | Revenue of the previous month. `NULL` in the first month |
| `revenue_change_idr` | numeric | `revenue_idr - prev_revenue_idr`. `NULL` for the current month |
| `customers_effect_idr` | numeric | Part of the change from more or fewer paying customers |
| `frequency_effect_idr` | numeric | Part of the change from orders per customer |
| `aov_effect_idr` | numeric | Part of the change from average order value. The three effects add up exactly to `revenue_change_idr` |
| `revenue_growth_pct` | numeric | Change versus the previous month, %. Empty for the current month |
| `is_last_complete_month` | boolean | True for last month |
| `months_ago` | int | `0` this month, `1` last month. "Last 12 complete months" is `is_complete_month AND months_ago <= 12` |
| `days_elapsed`, `projected_revenue_idr`, `projected_growth_pct` | | Current month only: days so far (today counts), **Revenue pace** to month end, and its change vs the previous month. Empty for complete months |

Do not add city effects to get the company effects: city *changes* add up to the company change, but each driver's company effect also includes the shift of revenue between cities with different AOVs. Read company effects from the `All cities` row.

### `analytics.customer_segments` — one row per customer with at least one paid order, as of today

| Column | Type | Meaning |
| --- | --- | --- |
| `customer_id` | bigint | Customer key. No contact details: look those up in the app admin |
| `city` | text | Account city (nullable) |
| `first_paid_order_date_wib`, `last_paid_order_date_wib` | date | First and latest paid order (WIB) |
| `days_since_last_order` | int | Today (WIB) minus `last_paid_order_date_wib`. Recency |
| `paid_orders` | bigint | Paid orders ever. Frequency |
| `lifetime_revenue_idr` | numeric | Sum of `total_idr` of their paid orders. Monetary |
| `is_high_value` | boolean | Top 20% by lifetime revenue (**High-value customer**) |
| `segment` | text | **Customer segment**: Champions, Loyal, Returning, New, Needs second order, At risk, Hibernating, Lost |
| `segment_rank` | int | 1 (Champions) to 8 (Lost), for sorting |
| `segment_group` | text | Engaged, New, Slipping or Lost: the eight segments rolled up for charts |

A snapshot of today: it cannot say which segment a customer was in last month. Segment movement over time needs monthly snapshots (Stage 2).

### Serving views — the final numbers behind each dashboard

Built on the views above so that any BI tool, and the monthly PDF, only selects and filters (see [`docs/bi_tools.md`](bi_tools.md)). Views with a `city` column have one row per city plus an `'All cities'` row where `is_company_total` is true: filter, never add city rows up to get a company ratio. Ratios and shares are final for their row; never average them.

| View | Grain | Columns |
| --- | --- | --- |
| `analytics.exec_kpis_monthly` | Complete month, company | `month_start`, `revenue_idr`, `paid_orders`, `aov_idr`, `paying_customers`, `new_customers`, `cancellation_rate_pct`; change vs the previous month: `revenue_change_pct`, `paid_orders_change_pct`, `aov_change_pct`, `paying_customers_change_pct`, `new_customers_change_pct`, `cancellation_rate_change_pts` (percentage points); `is_last_complete_month`; `months_ago`; `not_paid_pct` and `pending_or_cancelled_pct` (shares of the month's orders) |
| `analytics.revenue_bridge_monthly` | Complete month × city × step | `month_start`, `city`, `is_company_total`, `step_order` (1-4), `step` (previous revenue, then the three drivers), `amount_idr`, `is_last_complete_month`. Steps add up to the month's revenue |
| `analytics.city_scorecard_30d` | City + 'All cities', last 30 days incl. today | `revenue_30d_idr`, `revenue_growth_pct` (vs the 31 days before), `revenue_share_pct` (of the company), `paid_orders_30d`, `aov_30d_idr`, `active_customers_30d`, `new_customers_30d`, `repeat_rate_pct` |
| `analytics.city_order_outcomes_30d` | City + 'All cities', last 30 days | `orders_created`, `paid_pct`, `cancelled_pct`, `pending_pct`, `refunded_pct`, `cancelled_value_idr` |
| `analytics.customer_segment_summary` | City × segment + 'All cities' | `segment`, `segment_rank`, `segment_group`, `customers`, `customers_share_pct` and `revenue_share_pct` (within the city or company), `lifetime_revenue_idr`, `high_value_customers`, `avg_paid_orders`, `avg_days_since_last_order`, `recommended_action` |
| `analytics.customer_health` | City + 'All cities', now | `paying_customers`, `active_customers_30d`, `repeat_customers`, `repeat_rate_pct` |
| `analytics.dim_city` | City + 'All cities' | `city`, `is_company_total`, `sort_order`. The dimension a BI tool relates to each view's `city`, so one city filter drives a whole report |
| `analytics.customer_health_monthly` | Month, company, as of its last day (current month: today) | `as_of_date`, `paying_customers_to_date`, `repeat_customers_to_date`, `repeat_rate_pct`, `active_customers_30d`, `active_share_pct`, `is_complete_month`, `is_last_complete_month`, `months_ago` |
| `analytics.order_status_monthly` | Month × status | `orders`, `value_idr`, `share_pct` (of the month's orders), by status today; `is_complete_month`, `months_ago` |
| `analytics.product_sales_monthly` | Month × SKU (sold that month or the month before) | `units`, `revenue_idr`, `prev_revenue_idr`, `revenue_change_pct` (empty if no sales the month before), `revenue_share_pct` (of the month's item revenue); `is_complete_month`, `months_ago` |
| `analytics.weekday_sales_monthly` | Month × ISO weekday (1 = Monday) | `calendar_days`, `revenue_idr`, `avg_daily_revenue_idr` (days without sales count as zero), `pct_above_weakest_day`; `is_complete_month`, `months_ago` |
| `analytics.daily_revenue_trend` | Every calendar day from the first sale to today | `order_date_wib`, `month_start`, `paid_orders`, `revenue_idr` (zero on days without sales), `revenue_7d_avg_idr` (the 7 days ending that day), `days_ago` |
| `analytics.stock_outlook` | SKU × warehouse, now | `on_hand`, `is_low_stock`, `units_sold_30d` (paid, today and the 29 days before, all warehouses), `units_per_day`, `days_left` (empty without sales) |

### `analytics.stock_levels` — one row per SKU per warehouse, now

| Column | Type | Meaning |
| --- | --- | --- |
| `warehouse_id` | text | Warehouse |
| `sku` | text | Product code |
| `on_hand` | int | Units now |
| `is_low_stock` | boolean | `on_hand < 20`, the agreed threshold |
| `updated_at` | timestamptz | Last update |
| `updated_at_wib` | timestamp | Last update in WIB, whole seconds, for display |

## How to join

| From | To | On | Cardinality | Notes |
| --- | --- | --- | --- | --- |
| `analytics.orders` | `analytics.customer_first_order` | `customer_id` | many → 1 | Use for revenue by city |
| `analytics.order_items` | `analytics.orders` | `order_id` | many → 1 | Rarely needed: items already carry the date and paid flag |
| `analytics.order_items` | `analytics.stock_levels` | `sku` | many ↔ many | One SKU sits in several warehouses. Aggregate sales by `sku` first, then join |
| `analytics.daily_sales` | anything | `order_date_wib` | 1 per day | Already aggregated; do not join back to orders and sum again |

**Fan-out trap:** joining `orders` to `order_items` and then summing `orders.total_idr` counts each order once per line and inflates revenue. Sum order totals from `orders` (or `daily_sales`) and units or line totals from `order_items`, in separate subqueries.

**Two revenue totals:** sum of `orders.total_idr` (order revenue, the official number) and sum of `order_items.line_total_idr` (product sales) are close but not guaranteed equal, because the database does not enforce that an order total equals its lines. Use order revenue for company totals and product sales only to split by SKU.

## Example queries

Revenue, orders and AOV for one month:

```sql
SELECT
    sum(revenue_idr) AS revenue_idr,
    sum(paid_orders) AS paid_orders,
    round(sum(revenue_idr) / nullif(sum(paid_orders), 0)) AS aov_idr
FROM analytics.daily_sales
WHERE order_date_wib >= DATE '2026-11-01' AND order_date_wib < DATE '2026-12-01';
```

Revenue by city for one month:

```sql
SELECT c.city, sum(o.total_idr) AS revenue_idr
FROM analytics.orders AS o
INNER JOIN analytics.customer_first_order AS c ON o.customer_id = c.customer_id
WHERE o.is_paid
  AND o.order_date_wib >= DATE '2026-11-01' AND o.order_date_wib < DATE '2026-12-01'
GROUP BY c.city
ORDER BY revenue_idr DESC;
```

New customers per month:

```sql
SELECT date_trunc('month', first_paid_order_date_wib)::date AS month, count(*) AS new_customers
FROM analytics.customer_first_order
WHERE first_paid_order_date_wib IS NOT NULL
GROUP BY 1
ORDER BY 1;
```

Low-stock SKUs with their sales over the last 30 days (all warehouses):

```sql
SELECT s.warehouse_id, s.sku, s.on_hand, coalesce(v.units_30d, 0) AS units_sold_30d
FROM analytics.stock_levels AS s
LEFT JOIN (
    SELECT sku, sum(quantity) AS units_30d
    FROM analytics.order_items
    WHERE is_paid AND days_ago <= 30
    GROUP BY sku
) AS v ON s.sku = v.sku
WHERE s.is_low_stock
ORDER BY s.on_hand;
```

## What the data cannot answer (yet)

| Question | Why not | Where it lives instead |
| --- | --- | --- |
| Product names, categories, cost, margin | No `products` table; only SKU codes | App admin / spreadsheet |
| Which warehouse shipped an order | Orders have no `warehouse_id` | Not recorded |
| Status on a past date ("pending last Tuesday?") | `status` is overwritten | Needs history (Stage 2) |
| Stock on a past date | `on_hand` is overwritten | Needs snapshots (Stage 2) |
| Payment date, partial refunds, fees | Not in the app database | Midtrans export (`manual_exports/`) |
| Ad spend, ROAS, traffic source | Not in the app database | Google Ads export, weekly Sheet |
| Shipping cost or delivery city | Not stored | — |

## Local test data

The local database (`docker compose`) holds one of two datasets in the same tables. Views, role and queries are identical for both; only the rows differ. CI always uses the dummy data.

| | Dummy (`db/dev_seed.sql`) | Olist (`scripts/load_olist.py`) |
| --- | --- | --- |
| Load | `make up` on an empty volume, or `python scripts/load_olist.py --restore-dummy` | `python scripts/load_olist.py <folder with the Olist CSVs>` |
| Source | Generated, deterministic | Real Brazilian marketplace orders 2017-01 to 2018-08-21 ([Kaggle](https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce), CC BY-NC-SA 4.0), shifted by whole weeks to end this week |
| Customers / orders / order lines | 400 / 6,000 / 14,000 | ~95k / ~98k / ~101k |
| History | Last 400 days (13 complete months, always across a year end) | About 20 months |
| `customers.city` | Jakarta, Bandung, Surabaya, Yogyakarta | Brazilian state mapped to an Indonesian city (12 cities + `Other cities`) |
| `customers` personal data | Fake email; phone and address empty | Same |
| `orders.status` | All four values | `paid`, `cancelled`, `pending`; **no `refunded`** (Olist has none) |
| Prices | Coffee products, IDR | BRL x 3,000 rounded to Rp 100, shipping excluded |
| `sku` | 6 coffee codes, e.g. `ARABICA-GAYO-500` | ~33k codes `<CATEGORY>-<6 chars>`, e.g. `TELEPHONY-E7CC48`; the prefix is the Olist product category |
| Repeat customers | Nearly all | About 3% (typical for a marketplace) |
| `stock_levels` | 6 hand-written rows | **Synthetic**: the top 40 SKUs of the last 30 days over `JKT-1`, `SBY-1`, `BDG-1` |

Do not treat Olist patterns as KopiKita facts: they are a realistic stand-in for testing queries, dashboards and the report at scale.

## Performance notes

Only primary keys are indexed in the schema this repo knows about. Filters on `orders.created_at` and joins on `orders.customer_id` / `order_items.order_id` scan whole tables. That is fine at today's size; when a query nears the 60-second limit, ask the app team for indexes on those columns (on the primary) rather than raising the timeout. See [`docs/runbook.md`](runbook.md).
