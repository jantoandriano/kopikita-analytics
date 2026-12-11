# KopiKita analytics: tested metrics and dashboards on a read replica

KopiKita is a pretend Indonesian coffee e-commerce company with about 10 staff and one analyst. This repo is its whole Stage 1 data setup: no warehouse and no pipelines, just Postgres views on a read replica, Metabase on top, and a monthly PDF. It answers the founders' questions with numbers that are defined once, tested in CI and the same in any BI tool.

![C Level Dashboard: six KPI tiles comparing November with October, the revenue bridge and monthly revenue](docs/images/c_level_dashboard.jpg)

> **About the data.** The numbers come from the public [Olist](https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce) Brazilian e-commerce dataset (CC BY-NC-SA 4.0), about 98k real orders, mapped onto KopiKita's schema: Brazilian states become Indonesian cities, prices are converted to rupiah and dates are shifted to end this week. The patterns are real; they are not KopiKita facts. The figures below are a snapshot from 11 December 2026: month figures use complete months, segments are as of that day.

## What this project shows

| | |
| --- | --- |
| **Questions answered, with recommendations** | Four C-level questions, each answered as question → method → result → recommendation ([below](#case-study-four-questions-from-the-c-level)) |
| **One definition per metric** | 14 metrics defined in [`METRICS.md`](METRICS.md) and implemented once as Postgres views. Every dashboard reads those views |
| **Numbers proven in CI** | 17 data tests: invariants on real data and golden fixtures with hand-computed answers. Five planted bugs, from a timezone slip to a dropped formula term, each fail the build ([`tests/sql/`](tests/sql/)) |
| **BI-agnostic** | Every ratio, share and growth rate lives in the views; dashboard queries only select and filter, and a test enforces it. Tableau or Power BI get the same numbers with their own read-only role ([`docs/bi_tools.md`](docs/bi_tools.md)) |
| **Everything in Git** | Queries, metric views and the five dashboards (as id-free JSON). `make demo` builds the full stack from a fresh clone in about a minute |
| **Safe by design** | Metabase reads a replica as a read-only role: views only, no personal data, 60 s query limit. CI proves the role cannot read customer emails |

## Case study: four questions from the C-level

### 1. "Revenue jumped 43% in November. Why?"

- **Method.** Revenue = paying customers × orders per customer × average order value (AOV). The month-over-month change is split into one effect per driver with the log-mean (LMDI) decomposition, so the three effects add up exactly to the change, with no unexplained remainder.
- **Result.** November revenue was Rp 3.23 B, up Rp 970 M (+42.8%) on October. **90% of the increase came from more paying customers** (+Rp 877 M), 9% from larger orders (+Rp 85 M), and orders per customer barely moved (+Rp 8 M). 97% of November's paying customers were buying for the first time. The two months before fell for different reasons: September (−24%) lost customers, October (−11%) lost order value.
- **Recommendation.** November's growth came from acquisition, not loyalty: the campaign brought in new buyers, who bought once. Spend the next campaign on bringing those buyers back (see question 3) rather than on more acquisition at the same cost.

### 2. "Which cities matter, and is the growth broad?"

![Revenue drivers dashboard filtered to Malang: most of the city's November growth came from average order value](docs/images/revenue_bridge_malang.jpg)

- **Method.** The same decomposition per city, on the account city of each customer, plus a 30-day city scorecard (revenue, growth, share, AOV, active and new customers, repeat rate).
- **Result.** Jakarta brought in 39% of November revenue; Jakarta, Bandung and Surabaya together 61%. All 13 cities grew in November (+13.5% to +122%), mostly for the company's reason: more customers. **Malang is the exception: +122%, of which 78% came from larger orders**, not more customers.
- **Recommendation.** Treat Malang's jump as a few large baskets until proven otherwise: check which products drove it before planning stock or marketing around it. Keep the city budget weighted to the three big cities, which hold most of the revenue and grow with the company.

![City performance: the 30-day scorecard for all 13 cities](docs/images/city_performance.jpg)

### 3. "Do customers come back?"

![Customer health by city: Engaged, New, Slipping and Lost shares per city, next to the segment rules](docs/images/customer_health_by_city.jpg)

- **Method.** Each paying customer gets one segment from fixed rules on days since their last paid order and paid orders ever (Champions, Loyal, Returning, New, Needs second order, At risk, Hibernating, Lost). Fixed rules instead of RFM quintiles: with 97% one-time buyers, quintiles would split identical customers at random. High value = top 20% by lifetime revenue.
- **Result.** Only **3.0% of customers have ever ordered twice** (1.6–3.4% across cities). 58% are Lost (no order in six months), 34% are Slipping, and just 0.7% are Engaged. The largest group still within reach: **10,908 customers who bought once 1–3 months ago** ("Needs second order").
- **Recommendation.** Retention, not acquisition, is the growth lever. Send the "Needs second order" group a time-limited second-order voucher, and give the 200 highest-value slipping customers (the win-back list) a personal offer. Measure success as the repeat rate, now 3.0%.

### 4. "Are we losing orders after checkout?"

- **Method.** For orders created in a period, the share now paid, pending, cancelled or refunded, per month and per city.
- **Result.** Cancellations are rare but rising: 0.38% of orders in September, 0.62% in October, 1.09% in November, about one in 90 orders.
- **Recommendation.** Not yet a revenue problem, but it nearly tripled in two months. Find the cause (payment failures, stock-outs or changes of mind need different fixes) before it grows; the Operations dashboard shows it per city.

**What the data cannot answer yet:** delivery city (only the account city is stored), ad spend and return on it (Google Ads is a manual export), margins (no product costs), and an order's status on a past date (the app overwrites it). [`docs/SCHEMA.md`](docs/SCHEMA.md) lists these limits; [`docs/runbook.md`](docs/runbook.md) says when they justify a Stage 2 warehouse.

## Run it yourself

```bash
cp .env.example .env
make install
make demo        # Postgres + Metabase, first-time setup, every question and dashboard
```

Add `OLIST_DIR=<folder with the Olist CSVs>` for the realistic data shown above; without it, a small dummy dataset is used. Details are in [Run locally](#run-locally).

To put the demo online with public dashboard links (one small VM, HTTPS, nightly data refresh), see [`deploy/demo/`](deploy/demo/README.md).

## License

The code is under the [MIT License](LICENSE). The Olist data is not in this repo (download it from Kaggle) and stays under [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/); the screenshots in `docs/images/` show figures derived from it and are shared under the same licence.

---

## For the KopiKita team

The rest of this README is the operating manual: the rules, where the pieces live, and how to run and deploy them.

```
App Postgres (primary) ──streaming replication──▶ Read replica ──┬──▶ Metabase ──▶ dashboards
          ▲                                             ▲        └──▶ reports/ ──▶ monthly executive PDF
   analytics.* views                           read-only role `metabase_ro`
   (one definition per metric)                 (60 s statement timeout)

Midtrans settlements, Google Ads spend ──manual CSV export──▶ Google Sheets (weekly)
```

New here? [`HOW_IT_WORKS.md`](HOW_IT_WORKS.md) explains the moving parts, and [`docs/SCHEMA.md`](docs/SCHEMA.md) describes the tables and views.

### The rules this repo enforces

1. **Never query the primary.** Metabase connects only to the read replica, as a read-only user with a 60-second statement timeout. A bad query cannot slow down checkout.
2. **One definition per metric.** Revenue, active customer and the rest are defined once in [`METRICS.md`](METRICS.md) and implemented once as views in the `analytics` schema. Every saved question reads those views, never raw tables.
3. **Queries live in Git.** Every Metabase question comes from a `.sql` file in `queries/`. `make sync` pushes them to Metabase, so a change is reviewed in a pull request and can be rolled back.
4. **CI runs every query.** Each pull request starts a Postgres with the app schema, creates the views and runs every query. A typo or a renamed column fails in CI, not on the CEO's dashboard.
5. **CI checks the numbers, not just the SQL.** Data tests in `tests/sql/` assert invariants (driver effects add up to the change, cities add up to the company) and compare the views with hand-computed answers on tiny fixtures. A wrong formula fails in CI even when every query still runs.
6. **BI-agnostic.** Every ratio, share and growth rate is computed in the views; questions only select and filter (a test enforces it). Tableau, Power BI or Superset reading the same views, each with its own read-only role, show the same numbers as Metabase. See [`docs/bi_tools.md`](docs/bi_tools.md).

### Where this fits in the data engineering lifecycle

The data engineering lifecycle (from *Fundamentals of Data Engineering*, Reis & Housley) has five stages: generation, ingestion, storage, transformation and serving. Stage 1 keeps the first three as thin as possible, so the effort goes into transformation and serving.

```
Generation ──▶ Ingestion ──▶ Storage ──▶ Transformation ──▶ Serving
 app writes    replication    replica     analytics views    Metabase, PDF
```

| Stage | How Stage 1 does it | Where |
| --- | --- | --- |
| **Generation** | The app's Postgres (`public.*`, owned by the app team), plus Midtrans and Google Ads outside it | `db/dev_seed.sql` mirrors the app schema; `scripts/load_olist.py` loads realistic test data |
| **Ingestion** | Postgres streaming replication copies the app database to the replica with no code. Midtrans and Google Ads are exported by hand every Monday | Infrastructure (no code); `manual_exports/` |
| **Storage** | The read replica is the only store. Views store no data. Metabase keeps its own metadata in its own Postgres | `docker-compose.yml`, `metabase/docker-compose.yml` |
| **Transformation** | Views compute every metric at query time, in three layers shaped like dbt models: staging, metrics, serving. `analytics.orders` defines the paid flag and the WIB date for everything else | `db/views/`, `METRICS.md` |
| **Serving** | Saved Metabase questions, dashboards (designed in the Metabase UI, stored as JSON in Git), and the monthly PDF | `queries/`, `metabase/questions.yml`, `metabase/sync_questions.py`, `metabase/dashboards/`, `reports/` |

Some concerns span every stage. The book calls them "undercurrents":

| Undercurrent | Where |
| --- | --- |
| **Security** | `db/02_readonly_role.sql`: read-only, views only, 60 s timeout, 10 connections. Views leave out personal data. CI checks that `metabase_ro` cannot read `public.customers` |
| **Data management** | `METRICS.md`, `docs/SCHEMA.md`, query headers (`-- name / owner / answers`), monthly revenue reconciliation |
| **DataOps** | `.github/workflows/ci.yml`, `scripts/check_queries.py`, `tests/`, the replica lag question, `docs/runbook.md` |
| **Orchestration** | Minimal: `make` targets and the manual `sync` workflow. Nothing runs in batches, so nothing needs a scheduler |
| **Architecture** | `HOW_IT_WORKS.md`, plus the Stage 2 signals in `docs/runbook.md` |

**Why a replica?** It keeps analytics load away from the primary, so a heavy query can never slow down checkout. The primary does not have to be overloaded for this to matter; one bad dashboard during a promo is enough.

**What Stage 2 changes.** A warehouse arrives when the replica cannot hold or serve the data: other sources must be joined (ads, payments, POS, food delivery), history is needed that the app overwrites, or queries outgrow the replica. A warehouse always comes with pipelines:

- **App database:** batch extracts from the replica, or change data capture (CDC), which usually reads from the primary.
- **External sources** (Google Ads, Midtrans, POS, GoFood/GrabFood): pulled from their API, webhooks or exports straight into the warehouse's raw tables. A replica only applies to databases we own.
- **Transformation:** each view becomes a dbt model. `db/views/` is already split the dbt way: staging (the only layer that reads app tables), metrics, serving. A test keeps it that way.
- **Design:** [`docs/stage2_gcp.md`](docs/stage2_gcp.md) proposes BigQuery on GCP: architecture, SQL port, guardrails, cost, migration plan and risks.
- **Unchanged:** `METRICS.md` definitions, the hand-computed golden answers, and the questions' logic. Questions use no database-specific SQL (date windows are view columns like `days_ago` and `months_ago`, and a test enforces it), so moving them means changing the column-label quotes, not rewriting them.

### What is in here

| Path | What it is |
| --- | --- |
| `METRICS.md` | The metric definitions everyone agreed on |
| `db/views/` | `analytics` schema and views, one file per layer: `01_staging.sql`, `02_metrics.sql`, `03_serving.sql`. Applied in name order on the **primary** by the app team's migration tool; the replica copies them |
| `db/02_readonly_role.sql` | The `metabase_ro` role: read-only, views only, statement timeout |
| `db/dev_seed.sql` | A small copy of the app schema with fake data, for local work and CI |
| `queries/` | One file per saved question, with a header saying who owns it and what it answers |
| `metabase/` | Self-hosted Metabase (Docker) and `sync_questions.py`, which creates or updates questions from `queries/` |
| `reports/` | `build_exec_report.py`, which builds the monthly executive PDF from the views |
| `deploy/demo/` | Public portfolio demo on one VM: Olist data, Metabase with public links, HTTPS. Not the production design |
| `manual_exports/` | How and when to export Midtrans and Google Ads data, with CSV templates |
| `scripts/check_queries.py` | Runs every query against a database; used by CI |
| `scripts/load_olist.py` | Loads the public Olist dataset (~98k real orders) into the local database for realistic testing |
| `docs/SCHEMA.md` | Tables, views, joins, column meanings and what the data cannot answer |
| `docs/bi_tools.md` | Connecting Tableau, Power BI or another BI tool to the same views, with its own role |
| `powerbi/` | The Power BI version of the dashboards (`.pbip`, in Git) and its build guide |
| `docs/runbook.md` | What to do when something goes wrong, and the signals that mean it is time for Stage 2 |
| `docs/stage2_gcp.md` | Design proposal for Stage 2: a BigQuery warehouse on GCP, not built yet |
| `HOW_IT_WORKS.md` | How the pieces fit: data flow, guardrails, sync, CI, report |
| `CLAUDE.md` | Commands and rules for AI coding assistants working in this repo |

### Run locally

Requirements: Docker, Python 3.11+.

One command, from a fresh clone to every dashboard (about a minute once the images are pulled):

```bash
cp .env.example .env     # set the ports if 3000 or 5432 are taken
make install             # Python packages (pip install -r requirements.txt)
make demo                # Postgres + Metabase, first-time Metabase setup, questions, dashboards
```

`make demo` creates a local Metabase admin from `DEMO_ADMIN_EMAIL` / `DEMO_ADMIN_PASSWORD` in `.env`, connects the database as `metabase_ro`, syncs every question and imports every dashboard from `metabase/dashboards/`. Add `OLIST_DIR=<folder>` for the realistic Olist data. On a Metabase that is already set up it uses `METABASE_API_KEY` instead.

Day to day:

```bash
make check               # runs every query in queries/ against the local Postgres
make datatest            # data tests: invariants + golden fixtures
make sync                # questions, then dashboards, to Metabase
make dashboards-export   # after changing a dashboard in the Metabase UI: write it to Git
make test                # unit tests
```

Optional:

```bash
python scripts/load_olist.py <folder>   # swap the fake data for ~98k real Olist orders (Kaggle download)
python scripts/load_olist.py --restore-dummy
pip install -r reports/requirements.txt
make report MONTH=2026-11               # monthly executive PDF in reports/out/
```

`make down` deletes the local database **and** the local Metabase setup (account, API key, dashboards). Use `docker compose stop` / `docker compose start` to pause instead. No `make` (for example on Windows)? [`CLAUDE.md`](CLAUDE.md) lists the direct commands.

### Production setup (one time)

1. **Replica:** create a read replica of the app database (Cloud SQL, RDS, or a Postgres streaming replica).
2. **Views:** the app team adds the three files in `db/views/`, in name order, as a migration on the primary.
3. **Role:** run `db/02_readonly_role.sql` on the primary as an admin, with a strong password from your secret manager.
4. **Metabase:** deploy `metabase/docker-compose.yml` on a small VM (2 vCPU, 4 GB RAM is plenty). Put it behind HTTPS and Google sign-in, and back up its own Postgres daily.
5. **Connect:** in Metabase, add the replica as a database named **App replica** using `metabase_ro`, then run `make sync`.
6. **Report (monthly):** `python reports/build_exec_report.py --month YYYY-MM --dsn "<replica DSN as metabase_ro>"`, review the suggested actions, send the PDF.

### Cost

One small replica, one small VM, and a few hours a week of analyst time. That is the point of Stage 1: no new systems until a real pain appears. `docs/runbook.md` lists those pains.
