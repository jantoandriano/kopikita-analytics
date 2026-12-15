# Power BI version of the KopiKita dashboards

> **Status: planned.** This is the build guide. The report (`KopiKita.pbip`) is not in the repo yet.

The same dashboards as Metabase, rebuilt in Power BI Desktop on the **same serving views**, through
Power BI's own read-only role. Power BI computes nothing: every number, ratio and month-over-month
change already exists in a view and is covered by the data tests. If Power BI and Metabase ever
disagree, the report was built wrong, not the data.

```
analytics.* serving views ──┬──▶ Metabase          (metabase_ro)
  (tested in CI)            └──▶ Power BI Desktop  (powerbi_ro)  ──▶ powerbi/KopiKita.pbip (in Git)
```

The project is saved in the Power BI project format (`.pbip`): plain text files that diff and review
in a pull request, like `metabase/dashboards/*.json`.

## 1. Before you start

- **Power BI Desktop** (free, Windows): Microsoft Store or the Power BI download page.
- **The local stack running:** `docker compose start` (or `make up`), Postgres on `localhost:5432`.
- **The `powerbi_ro` role.** A fresh local database creates it (`db/local_role.sh`). On an older
  local database, create it once:

  ```bash
  docker compose exec -T app-db psql -U app -d kopikita -v role_name=powerbi_ro \
      -v role_password=localdev -f - < db/02_readonly_role.sql
  ```

  `localdev` is the local test password used for every local role. Production uses a real secret
  (see [`docs/bi_tools.md`](../docs/bi_tools.md)).

## 2. Connect

1. **Home → Get data → More… → PostgreSQL database.**
2. **Server:** `localhost:5432` · **Database:** `kopikita` · **Data connectivity mode: Import.**
   Import works like an extract: the data is copied on refresh, so clicking around the report
   never queries the database.
3. Credentials: the **Database** tab, user `powerbi_ro`, password `localdev`.
4. If Power BI says the server does not support encryption, accept the unencrypted connection.
   That is fine for this local Docker database only; a real replica must require SSL.

## 3. Load these views

In the Navigator, tick these eight (all under `analytics`) and click **Load**:

| View | Used for |
| --- | --- |
| `dim_city` | The one City slicer for the whole report |
| `exec_kpis_monthly` | KPI cards and their change vs the previous month |
| `revenue_bridge_monthly` | Waterfall: why revenue changed |
| `revenue_drivers_monthly` | Monthly revenue trend, city drivers |
| `city_scorecard_30d` | City scorecard |
| `city_order_outcomes_30d` | Paid / cancelled / pending shares |
| `customer_segment_summary` | Segment table and customer health by city |
| `customer_health` | Repeat rate, active customers |

## 4. Model: one City dimension

In **Model view**:

1. Delete any relationship Power BI created by itself.
2. Create one relationship from `dim_city[city]` (one) to the `city` column (many) of each of
   `revenue_drivers_monthly`, `revenue_bridge_monthly`, `city_scorecard_30d`,
   `city_order_outcomes_30d`, `customer_segment_summary` and `customer_health`. Cross-filter
   direction: **Single**.
3. Leave `exec_kpis_monthly` unrelated: it is the whole company only.

This is a star schema with `dim_city` in the middle. Because every city view also has an
`'All cities'` row, the slicer set to **All cities** shows company numbers that were computed
correctly in SQL, and a city shows that city. Nothing is added up in Power BI.

## 5. Column settings (do not skip)

Power BI sums numeric columns by default. Every number in these views is final for its row, so:

1. **Set every numeric column to "Don't summarize".** In Model view, select all numeric columns of
   a table (Ctrl+click), then **Properties → Summarize by → None**. This matters most for
   `*_pct`, `*_pts`, `aov_*`, `orders_per_customer` and `avg_*`: summing or averaging them gives
   wrong numbers.
2. **Sort by column:** `dim_city[city]` by `sort_order`, `revenue_bridge_monthly[step]` by
   `step_order`, `customer_segment_summary[segment]` by `segment_rank`.
3. **Data type:** `month_start` as **Date**.
4. **File → Options and settings → Options → Current file → Data load:** turn off
   **Auto date/time**, so Power BI does not add hidden date tables.

**No DAX measures for metrics.** Every value a visual needs is a column. Where a card needs an
aggregation, use **Maximum** on a filter that leaves one row (for example
`is_last_complete_month = True`): that selects the value, it does not compute one.

## 6. Pages

Add a **slicer on `dim_city[city]`** to pages 1 and 3: single select, default **All cities**.
To make the same slicer drive both pages, use **View → Sync slicers**.

### Page 1 "C Level" (mirrors the Metabase C Level Dashboard)

| Visual | Fields | Filters |
| --- | --- | --- |
| 6 × **Card (new)** | One each: `revenue_idr`, `paid_orders`, `aov_idr`, `paying_customers`, `new_customers`, `cancellation_rate_pct`. Add the matching `*_change_pct` (or `cancellation_rate_change_pts`) as a reference label | `exec_kpis_monthly[is_last_complete_month]` = True |
| **Waterfall chart** | Category `step`, Y-axis `amount_idr` (sorted by `step_order`, ascending) | `is_last_complete_month` = True |
| **Line chart** | X `month_start`, Y `revenue_idr` from `revenue_drivers_monthly` | `is_complete_month` = True |

- Conditional formatting on the change labels: green when ≥ 0, red when < 0. For the
  cancellation rate, the reverse: a rise is bad.
- Title the KPI cards "Whole company": they ignore the City slicer, like in Metabase.
- The Waterfall adds its own Total bar, which is this month's revenue.

### Page 2 "Cities"

| Visual | Fields | Filters |
| --- | --- | --- |
| **Table** "City scorecard (last 30 days)" | From `city_scorecard_30d`: `city`, `revenue_30d_idr`, `revenue_growth_pct`, `revenue_share_pct`, `paid_orders_30d`, `aov_30d_idr`, `active_customers_30d`, `new_customers_30d`, `repeat_rate_pct` | `is_company_total` = False; sort by `revenue_30d_idr` descending |
| **Table** "Order outcomes (last 30 days)" | From `city_order_outcomes_30d`: `city`, `orders_created`, `paid_pct`, `cancelled_pct`, `pending_pct`, `refunded_pct`, `cancelled_value_idr` | none ("All cities" stays as the comparison row) |
| **Table** "Revenue change by city" | From `revenue_drivers_monthly`: `city`, `revenue_idr`, `revenue_change_idr`, `revenue_growth_pct`, the three `*_effect_idr` | `is_last_complete_month` = True, `is_company_total` = False |

### Page 3 "Customers"

| Visual | Fields | Filters |
| --- | --- | --- |
| **Table** "Customer segments" | From `customer_segment_summary`: `segment`, `customers`, `customers_share_pct`, `revenue_share_pct`, `recommended_action`, `high_value_customers` | City slicer (All cities = company) |
| **100% stacked bar chart** "Customer health by city" | Y-axis `city`, X-axis `customers`, Legend `segment_group` | `is_company_total` = False; not affected by the slicer (Format → Edit interactions → None) |
| **Card** "Repeat rate" | `customer_health[repeat_rate_pct]` | City slicer |

Colours for `segment_group`, the same validated diverging palette as Metabase (blue = healthy,
red = slipping): Engaged `#1957a8`, New `#84b9f3`, Slipping `#f08f8f`, Lost `#9a1d1e`.

## 7. Check the numbers against Metabase

With the Olist data loaded in December 2026, these must match the Metabase C Level Dashboard
exactly (run `make datatest` first if in doubt):

| Check | Expected |
| --- | --- |
| Revenue, last complete month (Nov 2026) | 3,233,884,400 · change +42.8 |
| Paid orders / AOV | 7,728 (+38.4) / 418,463 (+3.2) |
| Paying / new customers | 7,656 (+38.0) / 7,460 (+38.3) |
| Cancellation rate | 1.09 · change +0.47 points |
| Waterfall steps (All cities) | Revenue Oct 2026 2,264,345,700 · Paying customers 876,594,829 · Orders per customer 7,865,756 · Average order value 85,078,115 |
| Slicer = Malang, waterfall | Average order value step 44,719,943 (the largest) |
| Customer segments, All cities | Lost is the largest segment, Champions the smallest |

Monthly figures stay the same until the data is reloaded; the 30-day and "as of today" views move
a little every day, in Metabase and Power BI alike.

## 8. Save into this repo

1. **File → Save as**, type **Power BI project files (*.pbip)**, folder `powerbi/`, name
   `KopiKita`. If the option is missing, enable it under **Options → Preview features**.
2. This creates `KopiKita.pbip`, `KopiKita.SemanticModel/` and `KopiKita.Report/`. The data cache
   and local settings are git-ignored. `.pbix` files are git-ignored too: they are binary and
   contain the data.
3. Open a pull request. In review, check that the semantic model contains **no DAX measures that
   compute metrics**: only the loaded views, the relationships and the column settings.

To refresh after the data changes: **Home → Refresh**.
