# Using another BI tool (Tableau, Power BI, Superset...)

Metabase is the BI tool for Stage 1, but nothing about the numbers depends on it. Every metric is
computed and tested once, in the `analytics` views; a BI tool only selects and filters. Tableau,
Power BI or Apache Superset reading the same views show the same numbers as Metabase and the
monthly PDF.

```
public.* ──▶ analytics.* metric views ──▶ analytics.* serving views ──┬──▶ Metabase   (metabase_ro)
              (METRICS.md, data tests)      (final numbers, tested)   ├──▶ Tableau    (tableau_ro)
                                                                      ├──▶ Power BI   (powerbi_ro)
                                                                      └──▶ PDF report
```

## What stays the same, whichever tool

| Part | Where |
| --- | --- |
| Metric definitions | [`METRICS.md`](../METRICS.md) |
| Metric and serving views | [`db/views/`](../db/views/) (staging, metrics, serving) |
| Data tests that prove the numbers | [`tests/sql/`](../tests/sql/) |
| Read-only role and its guardrails | [`db/02_readonly_role.sql`](../db/02_readonly_role.sql) |

Only the Metabase layer is Metabase-specific: `queries/`, `metabase/` (question sync, dashboards
as code) and `make demo`.

## Steps to connect a new tool

1. **Create its own role** on the primary (it replicates), with the same guardrails as Metabase:
   read-only transactions, views only, 60 s timeout, 10 connections.

   ```bash
   psql "$PRIMARY_ADMIN_URL" -v role_name=tableau_ro -v role_password="$TABLEAU_RO_PASSWORD" \
        -f db/02_readonly_role.sql
   ```

   One role per tool shows which tool runs which query (`pg_stat_activity.usename`) and lets
   you switch one tool off without touching the others. CI creates `metabase_ro`, `tableau_ro`
   and `powerbi_ro` and checks that each reads the views, cannot read `public.customers` and cannot
   write.

2. **Open the network path.** Metabase runs next to the replica. Cloud tools (Tableau Cloud,
   Power BI Service, Looker Studio) run on the vendor's servers, so the replica must be reachable
   from them: an IP allowlist with SSL required, or the vendor's gateway (Tableau Bridge, the
   Power BI on-premises gateway). This is a security decision for the app team, not a setting.

3. **Point it at the serving views** below, never at `public.*` (the role cannot anyway).

4. **Prefer extracts to live connections.** A live connection runs a query on every click and
   can hit the 60 s limit. A scheduled extract (hourly or daily) keeps the replica quiet.

## Which view for which dashboard

| Dashboard need | View | Grain |
| --- | --- | --- |
| One city filter for the whole report | `analytics.dim_city` | City, plus 'All cities'; relate it to each view's `city` |
| Headline KPI tiles | `analytics.exec_kpis_monthly` (values, `*_change_pct`, `is_last_complete_month`) | Complete month, company |
| Revenue and growth by month | `analytics.revenue_drivers_monthly` (`revenue_growth_pct`) | Month × city, plus 'All cities' |
| Why revenue changed (waterfall) | `analytics.revenue_bridge_monthly` | Month × city × step (sort by `step_order`) |
| City scorecard | `analytics.city_scorecard_30d` | City, plus 'All cities' |
| Order outcomes | `analytics.city_order_outcomes_30d` | City, plus 'All cities' |
| Customer segments | `analytics.customer_segment_summary` | City × segment, plus 'All cities' |
| Customer health | `analytics.customer_health` | City, plus 'All cities' |
| Customer list (win-back) | `analytics.customer_segments` | Customer (ids only, no contact details) |
| Daily trend | `analytics.daily_sales` | WIB day |
| Products, stock | `analytics.order_items`, `analytics.stock_levels` | Order line; SKU × warehouse |
| Monthly review (what the PDF shows) | `analytics.customer_health_monthly`, `order_status_monthly`, `product_sales_monthly`, `weekday_sales_monthly` | Month (× status, SKU or weekday) |
| Daily trend with a 7-day average, no gaps | `analytics.daily_revenue_trend` | Calendar day |
| Stock to reorder | `analytics.stock_outlook` (`units_per_day`, `days_left`) | SKU × warehouse |

Column meanings are in [`docs/SCHEMA.md`](SCHEMA.md).

## Rules for building dashboards in any tool

- **Filter, don't compute.** "The company" is `is_company_total = true` (city `'All cities'`);
  one city is `city = '<name>'`. Do not add up city rows to make a company number for ratios:
  the company row is already computed correctly.
- **Never average a ratio column.** `aov_idr`, `*_pct`, `orders_per_customer` and the shares are
  final for their row. Averaging them across rows (Tableau's default `AVG`, Power BI's default
  summarisation) gives a wrong number. Use the row for the scope you want, or ask for a new
  serving view.
- **Dates are WIB already.** Use `month_start`, `order_date_wib` and friends; do not convert
  `ordered_at` yourself.
- **"Last N days" and "last N months" are filters on view columns:** `days_ago <= 30`
  (0 = today in WIB), `months_ago <= 12` (0 = this month), `is_last_complete_month`. Do not
  build relative-date logic in the tool. With an extract, these columns are as of the last
  refresh, so refresh at least daily.
- **A number that no view provides goes into a view**, through a pull request with `METRICS.md`
  and a data test, not into a calculated field. That is what keeps every tool in agreement.

## Version control by tool

| Tool | How dashboards go into Git |
| --- | --- |
| Metabase | `metabase/dashboards/*.json` via `make dashboards-export` (this repo) |
| Tableau | Save as `.twb` (XML) and commit it; `.twbx` packages data and is binary |
| Power BI | Save as a Power BI project (`.pbip`): text files that diff well. Build guide for this repo's planned Power BI version: [`powerbi/`](../powerbi/README.md) |
| Apache Superset | `superset export-dashboards` produces YAML, close to this repo's approach |
| Looker | LookML is code by design; it can sit on top of these views |
