# How it works

[`README.md`](README.md) says what this repo is, and [`docs/team_guide.md`](docs/team_guide.md) how to run and deploy it. This file explains what happens under the hood: how a number gets from the app database to a dashboard or report, what stops a bad query from hurting the app, and how a change to a `.sql` file reaches Metabase.

Related: [`docs/SCHEMA.md`](docs/SCHEMA.md) describes every table, view and join; [`METRICS.md`](METRICS.md) defines the metrics; [`CLAUDE.md`](CLAUDE.md) is the short version of all this for AI coding assistants.

## The big picture

Data flows one way, from the app's tables to what people read. Each part only talks to its neighbours.

```
┌─────────────────────────────── App Postgres (primary) ───────────────────────────────┐
│  public.*      raw app tables (customers, orders, order_items, stock_levels)         │
│  analytics.*   views on top of public.*   ← db/views/ (staging, metrics, serving)    │
│  *_ro roles    one read-only role per BI tool  ← db/02_readonly_role.sql             │
└──────────────────────────────────────────┬───────────────────────────────────────────┘
                                           │ streaming replication (schema, views, roles, data)
                                           ▼
                              Read replica (read-only by nature)
                                           │
           ┌───────────────────────────────┼───────────────────────────────┐
           ▼ metabase_ro                   ▼ powerbi_ro, tableau_ro…       ▼ metabase_ro
  Metabase ← queries/ via sync      Other BI tools               reports/build_exec_report.py
           │                               │                               │
           ▼                               ▼                               ▼
  dashboards, ad-hoc questions      same numbers, own role       monthly executive PDF
```

| Layer | Lives in | Owned by | Purpose |
| --- | --- | --- | --- |
| Raw tables | App database, `public` schema | App team | What the app writes. Contains personal data. |
| Metric views | App database, `analytics` schema | Analyst (this repo) | The single, agreed definition of each metric. No personal data. |
| Saved questions | `queries/*.sql` → Metabase | Analyst (this repo) | What people see. Only read `analytics.*`. |
| Dashboards | Metabase | Whoever builds them | Arrange saved questions. Designed in the Metabase UI, stored in Git as `metabase/dashboards/*.json`. |
| Executive report | `reports/` → PDF | Analyst (this repo) | Monthly summary for the founders, from the same views. |
| Other BI tools | Power BI (planned, [`powerbi/`](powerbi/README.md)), Tableau… | Analyst (this repo) | Read the same views with their own read-only role, so they show the same numbers. See [`docs/bi_tools.md`](docs/bi_tools.md). |

Everything is created on the **primary** and copied to the replica by Postgres replication. Nothing in this repo is ever run against the replica directly, because a replica cannot be written to.

## 1. Metric views: one definition per number

[`db/views/`](db/views/) builds the `analytics` schema in three layers, one file each, applied in name order. The layers follow dbt's shape so that Stage 2 can turn each view into a model:

| File | Layer | Reads | Views |
| --- | --- | --- | --- |
| [`01_staging.sql`](db/views/01_staging.sql) | Staging: one view per app table; rename, convert to WIB, add flags | `public.*` (the only file allowed to) | `orders`, `customers`, `order_items`, `stock_levels` |
| [`02_metrics.sql`](db/views/02_metrics.sql) | Metric views from METRICS.md | Staging and metric views | `daily_sales`, `customer_first_order`, `order_outcomes_daily`, `monthly_sales_by_city`, `revenue_drivers_monthly`, `customer_segments` |
| [`03_serving.sql`](db/views/03_serving.sql) | Final numbers per dashboard and for the monthly PDF | Metric and staging views | `city_scorecard_30d`, `city_order_outcomes_30d`, `revenue_bridge_monthly`, `exec_kpis_monthly`, `customer_segment_summary`, `customer_health`, `dim_city`; for the PDF: `customer_health_monthly`, `order_status_monthly`, `product_sales_monthly`, `weekday_sales_monthly`, `daily_revenue_trend`, `stock_outlook` |

The views stack on top of each other, so a rule is written once and inherited:

```
public.orders ──▶ analytics.orders ──┬──▶ analytics.daily_sales          (revenue, paid orders, AOV)
                  (is_paid,          ├──▶ analytics.order_items          (units sold, paid orders only)
                   order_date_wib,   ├──▶ analytics.customer_first_order (new / active / repeat customers)
                   days_ago)         │      └──▶ analytics.customer_segments (RFM segment per customer, today)
                                     ├──▶ analytics.order_outcomes_daily (paid / pending / cancelled per city)
                                     └──▶ analytics.monthly_sales_by_city ──▶ analytics.revenue_drivers_monthly
                                          (paying customers per month)        (customers × frequency × AOV, LMDI)
public.order_items ─────────────────────▶ analytics.order_items
public.customers ───▶ analytics.customers ──▶ customer_first_order, order_outcomes_daily, monthly_sales_by_city
                      (city and sign-up day only, no email/phone/address)
public.stock_levels ────────────────────▶ analytics.stock_levels         (is_low_stock = on_hand < 20)
```

Three rules are decided in `analytics.orders` and nowhere else:

- **What counts as paid:** `is_paid = status = 'paid'`. Refunded, cancelled and pending orders drop out of every revenue number automatically.
- **Which day an order belongs to:** `order_date_wib`, the creation time converted to Asia/Jakarta. The app stores UTC; an order at 01:00 WIB belongs to that WIB day, not the previous UTC day.
- **How long ago that was:** `days_ago`, today in WIB minus `order_date_wib`. Monthly views carry `months_ago` (0 = this month). Questions filter on these (`days_ago <= 30`) instead of date maths, so they contain no Postgres-specific SQL and move unchanged to a warehouse; a unit test enforces it.

[`METRICS.md`](METRICS.md) is the human-readable version of these views. The two must change together, in the same pull request.

All views use `CREATE OR REPLACE`, so the files can be re-run as a migration without failing. That is also why a new column goes at the end of a view: Postgres cannot reorder or rename view columns in place.

**Serving views.** On top of the metric views sit the serving views (`exec_kpis_monthly`, `revenue_bridge_monthly`, `city_scorecard_30d`, `city_order_outcomes_30d`, `customer_segment_summary`, `customer_health`, plus the `dim_city` dimension): the final numbers behind each dashboard, with an `'All cities'` row where a city split exists. Every ratio, share, growth rate and period comparison is computed in the views, mostly there, so the questions in `queries/` and the monthly PDF only select and filter, and any BI tool reading the same views gets the same numbers. A unit test fails if a question or the PDF's SQL computes a ratio itself. See [`docs/bi_tools.md`](docs/bi_tools.md).

## 2. The read-only role: the safety net

[`db/02_readonly_role.sql`](db/02_readonly_role.sql) creates `metabase_ro`, the only user Metabase uses. Several independent guardrails stack up, so one mistake is not enough to cause harm:

| Guardrail | Setting | What it prevents |
| --- | --- | --- |
| Replica, not primary | Metabase's connection string | A heavy query slowing down checkout |
| Read-only transactions | `default_transaction_read_only = on` | Any write, even by accident |
| Query time limit | `statement_timeout = '60s'` | A runaway query holding the replica |
| Idle transaction limit | `idle_in_transaction_session_timeout = '5min'` | Forgotten open transactions blocking replication |
| Connection cap | `CONNECTION LIMIT 10` | Metabase exhausting the replica's connections |
| Views only | `GRANT SELECT` on `analytics`, nothing on `public` tables | Reading raw tables and personal data |

**Why can the role read views but not the tables behind them?** A Postgres view runs with the privileges of its *owner* (the app's migration user), not of the person querying it. So `metabase_ro` can `SELECT` from `analytics.orders`, which reads `public.orders` on its behalf, but `SELECT email FROM public.customers` fails with "permission denied". Personal data stays out because the views simply do not select those columns.

**One role per BI tool.** The script takes the role name: `-v role_name=tableau_ro -v role_password=...` creates a second role with exactly the same guardrails (the default is `metabase_ro`, and the old `-v metabase_password=...` still works). CI creates `metabase_ro`, `tableau_ro` and `powerbi_ro` and checks that each reads the views, cannot read `public.customers` and cannot write.

`ALTER DEFAULT PRIVILEGES` makes new views in `analytics` readable by `metabase_ro` without re-running the grant. Note that it only covers views created by the same database user that ran the role script. If the app's migration tool connects as a different user, re-run [`db/02_readonly_role.sql`](db/02_readonly_role.sql) after adding a new view (it is safe to re-run).

## 3. Saved questions: SQL files in Git

Each file in [`queries/`](queries/) is one Metabase question. It starts with a comment header:

```sql
-- name: Daily sales (last 30 days)          ← question title in Metabase (required)
-- owner: founder-finance                    ← who to ask about it (required)
-- answers: How much did we sell each day?   ← description (required)
-- metric: Revenue, Paid orders, AOV         ← which METRICS.md entries it uses (optional)
-- note: ...                                 ← remark for readers of the file (optional, not sent to Metabase)
SELECT ... FROM analytics.daily_sales ...
```

**Dashboard filters.** A query can take a filter in Metabase's syntax, always inside an optional clause so the question still runs when nothing is picked:

```sql
WHERE NOT is_company_total [[AND city = {{city}}]]
```

Each `{{name}}` becomes a text filter on the card. Wire it to a dashboard filter in the UI (the City performance dashboard maps one `City` filter to every city card). Put the filter where it does not change what the other rows mean: the city scorecard filters *after* computing each city's share of revenue, so the share stays a share of the company total.

[`metabase/questions.yml`](metabase/questions.yml) adds the chart type for each file (`table`, `bar`, `line`, `scalar`, `smartscalar`, `waterfall`), plus the name of the Metabase collection and of the database connection to use. Every `.sql` file must be listed there, or the sync refuses to run.

## 4. Sync: how a file becomes a Metabase question

[`metabase/sync_questions.py`](metabase/sync_questions.py) runs on `make sync`, or by [`.github/workflows/sync.yml`](.github/workflows/sync.yml). That workflow is manual-only for now (Actions → sync-metabase → Run workflow); once a hosted Metabase exists, set `vars.METABASE_URL` and `secrets.METABASE_API_KEY` and uncomment its `push` trigger so it runs whenever a change to `queries/`, `questions.yml` or `metabase/dashboards/` is merged to `main`. Until then, run `make sync` after merging.

```
load questions.yml ─▶ for each queries/*.sql: parse header ─▶ fail if header or yml entry missing
        │
        ▼
Metabase API (X-API-KEY header)
  1. find the database by name ("App replica")
  2. find the collection by name, or create it
  3. load every card already in that collection
  4. for each question:
       a card's description contains "source: queries/<file>.sql"?  ──yes──▶ PUT  (update it)
                                                                    ──no───▶ POST (create it)
  5. dashboards (metabase/dashboards.py import): for each metabase/dashboards/<key>.json,
       find the dashboard by "source: metabase/dashboards/<key>.json" (or its name), else create
       it, then replace its layout, filters and text with the file's
```

**Dashboards as code.** Dashboards are designed in the Metabase UI, then `make dashboards-export` writes each one in the dashboard collection to `metabase/dashboards/<key>.json`. The JSON has no Metabase ids, so the same file works on any Metabase: a card is named by its query file (`"card": "revenue_bridge"`), a link to another dashboard is written `dashboard://<key>`, and a filter's dropdown source is a query key too. Import resolves those to the ids of the Metabase it talks to. Export refuses a dashboard that uses a question made by hand in the UI: add it as a `.sql` file first, or the dashboard could not be rebuilt from Git. `import --dry-run` (in CI and `make lint`) checks that every card and link exists.

Things to know about the sync:

- **Git wins.** Every sync overwrites the name, description, SQL and chart type of each question. An edit made in the Metabase UI is lost on the next sync. Change the `.sql` file instead.
- **Matching uses the marker, not the name.** The description ends with `source: queries/<file>.sql`. Renaming the question in its header updates the existing card instead of creating a copy, so dashboards that use it keep working. Renaming the *file* creates a new card.
- **Filters are sent too.** Every `{{name}}` in the SQL is sent as a text template tag with an id derived from the name, so the id is the same on every sync and dashboard filter wiring survives it.
- **Chart settings reset.** `visualization_settings` is sent empty, so custom colors or column formatting set in the UI do not survive a sync. Only the `display` type from `questions.yml` is kept.
- **Nothing is deleted.** Removing a `.sql` file leaves its card in Metabase. Archive it in the UI by hand.
- **Only one collection is searched.** If someone moves a synced card to another collection, the next sync cannot find it and creates a new one.
- **`--dry-run`** parses and validates every file without calling Metabase. CI and `make lint` use it.

## 5. CI: every query runs before it is merged

[`.github/workflows/ci.yml`](.github/workflows/ci.yml) runs on every pull request. It rebuilds a miniature production in a throwaway Postgres:

1. **Lint:** `sqlfluff` on the queries, views and data tests (each view file must stay under sqlfluff's 20 KB limit, or it is skipped without a warning in CI), `ruff` on the Python. `.sqlfluff` uses the placeholder templater so Metabase's `[[ ]]` and `{{filter}}` syntax lints as plain SQL.
2. **Unit tests** ([`tests/`](tests/)): every query has a header and a chart type, no query mentions `public.`, no query computes a ratio or uses Postgres-specific date maths, only `01_staging.sql` reads `public.*`, the Metabase payload has the right shape, cards are matched by marker, every `{{filter}}` sits inside an optional `[[ ]]` clause, committed dashboards are id-free and use only known questions, and every data test says what it checks and reads only `analytics.*`.
3. **Dry-run sync:** every `.sql` file is listed in `questions.yml`, and every dashboard uses only questions from `queries/` and links only to known dashboards.
4. **Build the database** in production order: [`db/dev_seed.sql`](db/dev_seed.sql) (app schema + fake data), then the three files in [`db/views/`](db/views/) in name order, then one read-only role per BI tool (`metabase_ro`, `tableau_ro`, `powerbi_ro`).
5. **Run every query as `metabase_ro`** with [`scripts/check_queries.py`](scripts/check_queries.py): each runs in a read-only transaction with the 60 s timeout and is rolled back. A typo, a renamed column or a missing grant fails here. A query with a `{{filter}}` runs twice: with its `[[ ]]` clauses removed (no filter picked) and with them kept and each filter set to `'check'`. Queries over 5 s are flagged `SLOW` (with the small seed data this mostly catches very bad plans, not real production timings).
6. **Data tests** with [`scripts/run_data_tests.py`](scripts/run_data_tests.py): step 5 proves every query *runs*; these prove the numbers are *right*. Each test in [`tests/sql/`](tests/sql/) is a query that returns no rows when the data is right, run as `metabase_ro` in a read-only transaction:
   - **Invariants** (`tests/sql/invariants/`) hold on any data: revenue-driver effects add up exactly to the change, cities add up to the company, monthly revenue matches `daily_sales`, `daily_sales` matches the paid orders, every paying customer has exactly one segment, `days_ago` / `months_ago` / week starts agree with their dates, no view exposes email, phone or address.
   - **Golden tests** (`tests/sql/golden/<scenario>/`) load a tiny `fixture.sql` with hand-computed answers into a scratch database (`<db>_golden`, created and dropped by the script) and compare the views with them: LMDI effects per driver, the WIB date of an order at 00:30, no fan-out from item lines, every segment boundary (30 vs 31 days, 180 vs 181), `days_ago` and `months_ago` against the fixture's known offsets. Fixture dates are relative to today, so the expected numbers never go stale. Invariants cannot catch a wrong formula whose parts still add up (dropping the frequency effect, for example, moves it into the AOV effect); golden tests can.
7. **Build the monthly PDF** from the seed data as `metabase_ro`, so a view change that breaks the report fails the pull request.
8. **Prove the guardrails:** for each BI role, CI reads a view, then tries `SELECT email FROM public.customers` and `CREATE TABLE` in `analytics`; the build fails if either works.

**Tool versions are pinned** in `requirements.txt` and `reports/requirements.txt`, and the GitHub Actions by commit SHA, so a new release of ruff or sqlfluff cannot break CI unannounced. Dependabot ([`.github/dependabot.yml`](.github/dependabot.yml)) opens one grouped pull request a month per ecosystem, and CI checks it like any other change.

CI is only as good as [`db/dev_seed.sql`](db/dev_seed.sql). It must follow the app's real table definitions; when the app team renames or drops a column, update the seed and the views in the same release.

## 6. Local development

`make up` starts [`docker-compose.yml`](docker-compose.yml), which mirrors the CI build:

```
postgres:16 container (app-db) on first start runs, in order:
  01_seed.sql             ← db/dev_seed.sql           fake app schema and data
  02_views_1_staging.sql  ← db/views/01_staging.sql   analytics views, layer by layer
  02_views_2_metrics.sql  ← db/views/02_metrics.sql
  02_views_3_serving.sql  ← db/views/03_serving.sql
  03_role.sh              ← db/local_role.sh          metabase_ro and powerbi_ro, password "localdev"

metabase container on http://localhost:${METABASE_PORT:-3000} (stores its settings in an H2 file inside the container)
```

These scripts only run when the database volume is empty, so later changes need a nudge:

- **A view changed:** re-apply the views; data and Metabase stay as they are:

  ```bash
  for f in db/views/*.sql; do docker compose exec -T app-db psql -U app -d kopikita -v ON_ERROR_STOP=1 < "$f"; done
  ```

- **Seed rows changed:** `python scripts/load_olist.py --restore-dummy` reloads `db/dev_seed.sql` into the existing tables.
- **A table definition in the seed changed:** `make down && make up`, the only case that needs a fresh volume. Read the warning below first.

**`make down` also deletes your local Metabase setup.** The local Metabase keeps its admin account, database connection, API key and dashboards inside its container, and `docker compose down` removes containers. To pause without losing anything, use `docker compose stop` and `docker compose start`. To reload data without touching Metabase, use the loader below.

Set `METABASE_PORT` in `.env` if port 3000 is taken (and match `METABASE_URL`).

`make check` connects as `metabase_ro:localdev`, so local runs hit the same permission errors and timeout as CI and production.

`make demo` sets up a fresh local Metabase in one command ([`scripts/demo.py`](scripts/demo.py)): it creates the admin account, connects `app-db` as `metabase_ro` under the name **App replica**, creates an API key, and syncs every question and dashboard. Set `OLIST_DIR=<folder>` to load the Olist data first. To do it by hand instead: set up Metabase in the browser, add the `app-db` database as **App replica** (host `app-db`, user `metabase_ro`, password `localdev`), create an API key, put it in `.env`, and run `make sync`.

### Realistic test data (optional)

The dummy seed is small (400 customers, 6,000 orders over 400 days), which hides problems that only show at scale: slow queries, crowded charts, a report that lists 50 items. [`scripts/load_olist.py`](scripts/load_olist.py) replaces the rows in the four app tables with the public Olist e-commerce dataset, about 98k real orders:

```
Olist CSVs (downloaded from Kaggle, kept outside the repo)
  ─▶ map to the app schema: unique person → customer, Brazilian state → Indonesian city,
     Olist status → paid / pending / cancelled, BRL → IDR, product → SKU
  ─▶ keep 2017-01-01 … 2018-08-21 and shift forward by whole weeks so the data ends this week
  ─▶ add synthetic stock levels (Olist has none)
  ─▶ TRUNCATE + COPY into public.*   (views, role and Metabase are untouched)
```

It only runs against localhost and finishes in about 15 seconds. `--restore-dummy` puts `db/dev_seed.sql` back. CI always uses the dummy seed. How the two datasets differ (no refunds in Olist, 3% repeat customers, made-up stock) is in [`docs/SCHEMA.md`](docs/SCHEMA.md#local-test-data).

## 7. Production Metabase

[`metabase/docker-compose.yml`](metabase/docker-compose.yml) runs three containers on one VM:

- **metabase**: listens only on `127.0.0.1:3000`; a reverse proxy in front adds HTTPS and Google sign-in. `MB_ENCRYPTION_SECRET_KEY` encrypts the stored replica password. Reports use the Asia/Jakarta timezone, matching the views.
- **metabase-db**: Postgres for Metabase's own data (users, dashboards, questions). The default H2 file is avoided because it corrupts easily.
- **backup**: `pg_dump` of `metabase-db` once a day into `./backups`, keeping 14 days. A failed dump leaves no file and is retried a minute later. Copy that folder off the VM. Dashboards are also in Git (`metabase/dashboards/`), so `make sync` can rebuild them on an empty Metabase.

The public portfolio demo ([`deploy/demo/`](deploy/demo/README.md)) reuses these three services through Compose `extends`, and adds a local Postgres with the Olist data in place of the replica, Caddy for HTTPS (sign-in allowed only from the owner's IP, public links open to all) and a nightly reload that keeps the shifted Olist dates ending this week.

## 8. Monthly executive report

[`reports/build_exec_report.py`](reports/build_exec_report.py) turns one month of data into a 3-page PDF for the founders:

```
serving views (as metabase_ro, same numbers as Metabase; the script only selects and filters)
  exec_kpis_monthly ........ KPI tiles and their change vs the previous month, order shares
  customer_health_monthly .. customers so far, repeat rate, active (30d) at the month's end
  order_status_monthly ..... where orders end up
  product_sales_monthly .... top products and their change
  revenue_drivers_monthly .. revenue by city; pace of the month in progress
  weekday_sales_monthly .... strongest and weakest weekday
  daily_revenue_trend ...... daily revenue with the 7-day average
  stock_outlook ............ low stock, sales per day, days left
  ─▶ page 1: KPI tiles, headlines, suggested actions    (text written from the numbers)
     page 2: charts (matplotlib)                          page 3: tables and definitions
  ─▶ reports/out/kopikita_exec_report_<YYYY-MM>.pdf      (git-ignored)
```

- **Headlines are generated, actions are rules.** Each headline is a sentence template filled with numbers. Suggested actions fire on fixed thresholds: new customers at less than half of last month, repeat rate under 10% (or flat revenue with mostly loyal buyers), pending plus cancelled orders above 10%, and any low stock. The analyst reads and edits them before sending.
- **Built to stay short at scale.** Charts show the top 8 products and cities. Low stock becomes one action naming the three items that run out first, and a table of the 15 most urgent.
- **Run it** with `make report MONTH=2026-11`, or `python reports/build_exec_report.py --month 2026-11 --dsn "<replica DSN>"` for production. The month must be complete. Its extra packages (matplotlib, reportlab) are in [`reports/requirements.txt`](reports/requirements.txt), installed only for the CI step that builds a PDF.
- **Not a metric source.** Every number comes from a serving view; Python only picks rows (the top 8, the strongest weekday), applies the action thresholds and formats. A number the report needs and no view provides goes into a view first, with a data test, like any question. [`tests/test_report.py`](tests/test_report.py) fails if the report reads anything but `analytics.*`, computes a ratio in SQL or uses Postgres-specific SQL.
- **The month-so-far line** appears only when the report is for the last complete month, so rebuilding an old month gives the same page as when it was sent.

## 9. Data outside the database

Midtrans settlements and Google Ads spend are not in the app database. The analyst exports them every Monday and pastes them into a Google Sheet, following [`manual_exports/README.md`](manual_exports/README.md). Weekly ROAS and the monthly revenue reconciliation (partial refunds, fees) happen in that Sheet, not in Metabase. Loading them automatically is part of Stage 2 ([`docs/stage2_gcp.md`](docs/stage2_gcp.md)).

## Where things go wrong

[`docs/runbook.md`](docs/runbook.md) covers the routine jobs, how to make the common changes, symptoms and fixes (timeouts, replica lag, numbers that move, lost UI edits, permission and migration errors, failing data tests), and the signals that it is time to move to Stage 2. The Stage 2 design is [`docs/stage2_gcp.md`](docs/stage2_gcp.md).

## Cheat sheet: which file do I change?

| I want to… | Change | Then |
| --- | --- | --- |
| Add a dashboard question | New `queries/<name>.sql` + entry in `metabase/questions.yml` | `make check`, PR, merge, `make sync` |
| Fix a question's SQL or title | The `.sql` file | Same as above |
| Change how a metric is calculated | `METRICS.md` + the view in `db/views/`, same PR, owner approves | `make datatest`; update the golden test's expected numbers only if the definition changed on purpose, recomputed by hand. New columns go at the end of the view. App team ships `db/views/` as a migration on the primary |
| Add a new metric | `METRICS.md` first, then a view, then a query, then a golden test with hand-computed answers | Same as above |
| Expose a new column to Metabase | The view (never a raw-table grant) | Same as above |
| Change the chart type | `metabase/questions.yml` | Merge, `make sync` |
| Build or rearrange a dashboard | Metabase UI | `make dashboards-export`, PR, merge. The next sync keeps it; without the export, the next sync puts the Git version back |
| Send the monthly report | Nothing | `make report MONTH=YYYY-MM`, review the suggested actions, send the PDF |
| Change what the report says | Wording and layout: `reports/build_exec_report.py`. A new number: a view first, as for a question | Rebuild a past month and compare the PDF |
| Test with realistic data locally | Nothing | `python scripts/load_olist.py <Olist folder>`; `--restore-dummy` to go back |
| See a view change in the local database | Nothing | Re-apply `db/views/` ([section 6](#6-local-development)) |
| Connect Power BI, Tableau or another tool | Nothing in the views | [`docs/bi_tools.md`](docs/bi_tools.md): its own role, then point it at the serving views |
