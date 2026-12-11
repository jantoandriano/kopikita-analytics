# Stage 2 design: a BigQuery warehouse on GCP

| | |
| --- | --- |
| **Status** | Proposal, not built |
| **Date** | 11 December 2026 |
| **Owner** | Analyst (this repo) |
| **Needs from** | App team (Postgres change, about 2–3 days), founders (budget and go decision) |
| **Decision asked** | Approve the design now; build when a Stage 2 signal fires (see [When](#1-when-to-build-it)) |

## Summary

Stage 1 runs metrics as Postgres views on a read replica. It stops working when we need data that is not in the app database (ad spend, payments), history that the app overwrites (order status last Tuesday), or more scale than the replica can give.

Stage 2 adds a BigQuery warehouse in the Jakarta region:

- **Datastream** copies the app database into BigQuery continuously (change data capture).
- **BigQuery Data Transfer** loads Google Ads.
- **A small Cloud Run job** loads Midtrans.
- **dbt** turns the current views into models.

Dashboards and the PDF report keep reading the same `analytics.<name>` tables with the same columns, so **no dashboard is redesigned**.

At today's volume the infrastructure costs well under USD 25 a month. The real cost is about **6–10 weeks of analyst time** and **2–3 days of app-team time**.

Two preparation steps are already done (PR #10). The views are split into dbt-shaped layers (`db/views/01_staging`, `02_metrics`, `03_serving`). The questions in `queries/` contain no Postgres-specific SQL, and a test keeps it that way.

---

## 1. When to build it

Stage 2 starts when one of the signals in [`runbook.md`](runbook.md#when-to-move-to-stage-2) happens **every week**. Each signal maps to the part of this design that fixes it:

| Signal (from the runbook) | Fixed by |
| --- | --- |
| Teams disagree on a number because the data sits in different systems | Ads and Midtrans in the same warehouse, reconciliation mart ([§3.3](#33-new-data-and-what-it-answers)) |
| The Monday manual export takes over an hour, gets skipped, or is needed daily | Google Ads transfer and Midtrans loader replace `manual_exports/` |
| We need history the app overwrites ("status last Tuesday?") | Datastream append-only mode keeps every change ([§3.1](#31-ingestion)) |
| Queries time out even with good filters, or the replica lags during promos | Marts are pre-built tables; BI no longer touches the replica |
| More than one or two people write SQL | dbt project, per-PR CI datasets, model ownership |

**Status in December 2026:** no signal fires weekly yet. The most likely first trigger is **weekly ROAS per city**: marketing asks for it, and it needs Google Ads spend joined to app revenue, which Stage 1 cannot do.

**Recommendation:** approve the design now and schedule the one slow prerequisite, turning on logical decoding on the primary (it needs a restart), in the app team's next maintenance window. Start Phase 1 when a signal fires. Lead time from there is about 6 weeks instead of 8–10.

## 2. Goals and non-goals

**Goals**

1. Every number in `METRICS.md` comes out of BigQuery identical to Stage 1, proven by the same hand-computed golden answers.
2. The BI contract stays: dataset `analytics` keeps every current view name and column, so `queries/`, the Metabase dashboards, the Power BI report and the PDF report only change their connection.
3. New questions become answerable: ROAS per city, revenue vs settled payments, order status on a past date, segment movement month over month.
4. Personal data (email, phone, address) never reaches BigQuery.
5. Same engineering standards as Stage 1: everything in Git, CI before merge, data tests, one identity per BI tool.

**Non-goals**

- Real-time dashboards. Hourly marts are enough for every current question.
- Replacing Metabase or Power BI.
- Product margins: the app has no product costs. That needs a cost table from finance first, which is a separate project.
- Machine learning, reverse ETL, a data catalogue. Not needed at 10 staff.

## 3. Architecture

```mermaid
flowchart LR
    subgraph sources ["Sources"]
        PG[("App Postgres<br/>primary")]
        ADS["Google Ads"]
        MT["Midtrans API"]
    end
    subgraph gcp ["GCP project kopikita-data (asia-southeast2, Jakarta)"]
        DS["Datastream<br/>(CDC, append-only)"]
        DTS["BigQuery Data<br/>Transfer (Ads)"]
        CR1["Cloud Run job<br/>midtrans-loader"]
        subgraph bq ["BigQuery"]
            RAW["raw_app<br/>raw_google_ads<br/>raw_midtrans"]
            STG["staging<br/>(views)"]
            AN["analytics<br/>(tables + views)<br/>= BI contract"]
        end
        CR2["Cloud Run job<br/>dbt build (hourly)"]
        SCH["Cloud Scheduler"]
    end
    subgraph bi ["Consumers"]
        MB["Metabase<br/>sa-metabase"]
        PBI["Power BI<br/>sa-powerbi"]
        PDF["PDF report<br/>sa-report"]
    end
    PG -- "logical replication slot<br/>(no PII columns)" --> DS --> RAW
    ADS --> DTS --> RAW
    MT --> CR1 --> RAW
    RAW --> STG --> AN
    SCH --> CR2 -. "builds" .-> AN
    AN --> MB & PBI & PDF
```

The replica stays in place during the parallel run and as a rollback path ([§6](#6-migration-plan)). After cutover it can be removed, or kept for app-team operational queries.

### 3.1 Ingestion

| Source | Tool | Lands in | Freshness | Notes |
| --- | --- | --- | --- | --- |
| App Postgres: `orders`, `order_items`, `customers`, `stock_levels` | **Datastream**, PostgreSQL source → BigQuery destination, **append-only** write mode | `raw_app` | Minutes | Reads the primary's write-ahead log through a logical replication slot. `customers` excludes `email`, `phone` and `address_line` ([§3.4](#34-security-and-guardrails)) |
| Google Ads | **BigQuery Data Transfer Service**, Google Ads connector | `raw_google_ads` | Daily | Replaces `manual_exports/google_ads_spend_template.csv` |
| Midtrans | **Cloud Run job** `midtrans-loader`, daily: reads transaction and settlement status from the Midtrans API, writes newline-delimited JSON to Cloud Storage, loads into BigQuery | `raw_midtrans` | Daily | Replaces `manual_exports/midtrans_settlements_template.csv`. No customer name, email or phone fields are requested |

**Why append-only for the app tables.** Merge mode keeps only the current row, like the app. Append-only keeps one row per change, which is the order-status history Stage 1 cannot provide. The staging layer takes the latest row per key for "current" views. At about 5,000 orders a month the extra rows cost nothing measurable.

**Why Datastream and not a batch extract.** A nightly extract would also work at this size. Datastream gives change history with no code to maintain and no load on the replica, and it costs a few dollars a month at our volume. Its one real risk is on the primary (the replication slot), covered in [§7](#7-risks).

### 3.2 Transformation: dbt

The current views become dbt models, one model per view, in a `dbt/` folder in this repo. They are built with `dbt-bigquery`.

| Layer | dbt folder | BigQuery dataset | Materialized as | Built |
| --- | --- | --- | --- | --- |
| Raw | (sources) | `raw_app`, `raw_google_ads`, `raw_midtrans` | Tables written by the loaders | Continuously / daily |
| Staging (`01_staging.sql` today) | `models/staging/` | `staging` | **Views**: latest row per key, rename, cast, UTC → WIB, `is_paid` | Always current |
| Metrics (`02_metrics.sql`) | `models/metrics/` | `analytics` | **Tables** | Hourly |
| Serving (`03_serving.sql`) | `models/serving/` | `analytics` | **Tables** | Hourly |
| BI contract for staging names | `models/serving/contract/` | `analytics` | **Views** over staging: `orders`, `order_items`, `customers`, `stock_levels` | Always current |

**The BI contract.** Today's questions read `analytics.orders`, `analytics.order_items` and `analytics.stock_levels` directly, so those names stay in `analytics` as thin views over staging. Every other current view name becomes a table of the same name and columns. dbt [model contracts](https://docs.getdbt.com/docs/collaborate/govern/model-contracts) on the `analytics` models fail the build if a column disappears or changes type.

| Stage 1 view | Stage 2 model |
| --- | --- |
| `analytics.orders`, `customers`, `order_items`, `stock_levels` | `stg_app__orders`, `stg_app__customers`, `stg_app__order_items`, `stg_app__stock_levels`, exposed as same-name views in `analytics` |
| `daily_sales`, `customer_first_order`, `order_outcomes_daily`, `monthly_sales_by_city`, `revenue_drivers_monthly`, `customer_segments` | Same names, tables in `analytics` |
| `city_scorecard_30d`, `city_order_outcomes_30d`, `revenue_bridge_monthly`, `exec_kpis_monthly`, `customer_segment_summary`, `customer_health`, `dim_city` | Same names, tables in `analytics` |

**Why tables, rebuilt hourly.** In BigQuery every query on a view re-scans its sources and is billed. A dashboard opening 12 cards would recompute the revenue drivers 12 times. Full rebuilds of every model take seconds at this size. Switch the order-based models to incremental only when a build passes about 5 minutes.

**"Today" becomes build time.** Columns like `days_ago`, `months_ago` and `is_last_complete_month` are computed when the table is built, not when it is read. One macro, `today_wib()`, defines today everywhere (`CURRENT_DATE('Asia/Jakarta')`), so tests can pin it. A one-row table `analytics.build_info` (`built_at_wib`) feeds a "Data as of" line on each dashboard.

**Orchestration.** A Cloud Scheduler trigger runs a Cloud Run job (`dbt build`) every hour from 06:00 to 23:00 WIB and once overnight. The job image is built from this repo on merge to `main`. Cloud Composer (managed Airflow) is rejected: its minimum running cost is far above the whole rest of this design, for a single job.

### 3.3 New data and what it answers

| New model | From | Answers |
| --- | --- | --- |
| `order_status_history` | `raw_app.orders` change rows | "Was this order pending last Tuesday?", time from order to paid, pending orders that later cancel |
| `marketing_spend_daily` | `raw_google_ads` + seed `campaign_city.csv` (campaign → city, kept by marketing) | Ad spend per day, campaign and city |
| `roas_monthly_by_city` | `marketing_spend_daily` + `monthly_sales_by_city` | Revenue per rupiah of ad spend, per city and month. The likely first trigger |
| `payments` | `raw_midtrans` | Settlement time, payment type, refunds and partial refunds |
| `revenue_reconciliation_monthly` | `payments` + `daily_sales` | App revenue vs settled money per month, with the gap explained (refunds, unsettled). Replaces the manual reconciliation tab |
| `customer_segments_monthly` | Snapshot of `customer_segments` on the 1st of each month | Segment movement over time (SCHEMA.md lists this as impossible in Stage 1) |
| `stock_levels_daily` | Snapshot of `stock_levels` at 23:00 WIB | Stock on a past date |

Each new metric goes into `METRICS.md` first, then gets a model and golden tests, as in Stage 1.

### 3.4 Security and guardrails

Each Stage 1 guardrail has a Stage 2 equivalent:

| Stage 1 | Stage 2 |
| --- | --- |
| `metabase_ro` sees only `analytics` views, never `public` | BI service accounts get BigQuery Data Viewer **on dataset `analytics` only**. `analytics` is an [authorized dataset](https://cloud.google.com/bigquery/docs/authorized-datasets) on `staging` and `raw_*`, so its views read sources the BI identities cannot |
| One role per BI tool (`metabase_ro`, `powerbi_ro`, `tableau_ro`) | One service account per tool: `sa-metabase`, `sa-powerbi`, `sa-report`. Who ran what: `INFORMATION_SCHEMA.JOBS` by `user_email`, as `pg_stat_activity.usename` today |
| Read-only transactions | Viewer role has no write permission on any dataset |
| 60 s statement timeout | Custom quota "query usage per day per user" on each BI service account (start at 50 GiB/day). `maximum_bytes_billed` in the dbt profile. CI rejects a question whose dry run scans more than 1 GiB |
| 10 connections | Not needed: BigQuery has no connection pool to exhaust |
| No email, phone or address in views; CI checks `metabase_ro` cannot read `public.customers` | The columns are excluded **at the source**: a Postgres publication with a column list (`customers (id, city, created_at, updated_at)`), plus Datastream's object exclusion for the initial backfill. A scheduled test fails if any column named like email, phone or address exists in **any** dataset, `raw_*` included |
| Replica keeps analytics load off the primary | Datastream's CDC reads the write-ahead log; only the one-off backfill reads the tables. BI never touches Postgres |

**Region and data residency.** All datasets, the Datastream stream, Cloud Run and Cloud Storage live in `asia-southeast2` (Jakarta). No personal data leaves the app database. Ask whoever handles compliance to confirm this is enough under Indonesia's personal data protection law (UU PDP) before Phase 1.

**No keys.** GitHub Actions and Cloud Run use Workload Identity Federation and attached service accounts. No service-account JSON keys exist.

## 4. Porting the SQL

PR #10 moved all date maths out of the questions, so **the questions only need their column-label quotes changed** (`"Revenue (IDR)"` → `` `Revenue (IDR)` ``, a mechanical find-and-replace), plus `ops_replica_lag.sql`, which is replaced by a freshness question. The views are where the dialect work is:

| Postgres (today) | BigQuery | Watch out |
| --- | --- | --- |
| `(ts AT TIME ZONE 'Asia/Jakarta')::date` | `DATE(ts, 'Asia/Jakarta')` | Datastream lands `timestamptz` as `TIMESTAMP` (UTC), so this stays one rule in staging |
| `(now() AT TIME ZONE 'Asia/Jakarta')::date` | `{{ today_wib() }}` → `CURRENT_DATE('Asia/Jakarta')` | One macro, so tests can pin today |
| `date_trunc('month', d)::date` | `DATE_TRUNC(d, MONTH)` | |
| `date_trunc('week', d)` (Monday) | `DATE_TRUNC(d, ISOWEEK)` | `WEEK` starts on **Sunday**. `first_paid_week_start` would silently shift |
| `count(*) FILTER (WHERE c)` | `COUNTIF(c)` | |
| `sum(x) FILTER (WHERE c)` | `SUM(IF(c, x, NULL))` | |
| `generate_series(a, b, interval '1 month')` | `UNNEST(GENERATE_DATE_ARRAY(a, b, INTERVAL 1 MONTH))` | |
| `d - interval '1 month'`, `d - 30`, `d1 - d2` | `DATE_SUB(d, INTERVAL 1 MONTH)`, `DATE_SUB(d, INTERVAL 30 DAY)`, `DATE_DIFF(d1, d2, DAY)` | |
| `x::numeric`, `100.0 * a / b` | `CAST(x AS NUMERIC)`, `NUMERIC '100' * a / b` | In BigQuery `100.0` is `FLOAT64` and `/` on two integers returns `FLOAT64`. Keep money and percentages `NUMERIC` so rounding matches Postgres to the last digit |
| `CROSS JOIN LATERAL (VALUES (...), (...))` | `CROSS JOIN UNNEST([STRUCT(1 AS step_order, ...), ...])` | `revenue_bridge_monthly` only |
| `to_char(d, 'Mon YYYY')` | `FORMAT_DATE('%b %Y', d)` | |
| `GROUPING SETS`, `grouping()`, `percent_rank()`, `ln()`, named `WINDOW` | Same | |
| `extract(ISODOW FROM d)` (tests) | `EXTRACT(DAYOFWEEK FROM d)` | `DAYOFWEEK` is 1 = **Sunday** |

**The PDF report** needs no SQL port: since PR #14 it reads only serving views with plain selects and filters, which `tests/test_report.py` enforces. Only its database client changes, from psycopg to the BigQuery client (`%(start)s` parameters become `@start`).

The golden tests are the safety net for every "watch out" in this table: they compare against hand-computed numbers, so a silent week-start shift or a float rounding difference fails the build.

## 5. Testing and CI

| Stage 1 | Stage 2 |
| --- | --- |
| `tests/sql/invariants/*.sql` (return rows on failure) | dbt **singular tests**: same contract, same SQL after the dialect port. Run on every build in production too |
| `tests/sql/golden/<scenario>/` with `fixture.sql` in a scratch database | dbt **unit tests** (dbt 1.8+): fixture rows as `given`, hand-computed rows as `expect`, `today_wib()` pinned. **The expected numbers are copied unchanged**; they are engine-independent, which is the point |
| `scripts/check_queries.py` runs every question as `metabase_ro` | Same script with a BigQuery backend: a **dry run** of each question (syntax and bytes scanned) as `sa-metabase`, then a real run on the CI dataset |
| `db/dev_seed.sql` is the contract with the app schema | dbt **source definitions** with column tests on `raw_app`, plus the same seed loaded as CI fixture tables shaped like Datastream's output |
| Replica lag question | `dbt source freshness` (warn at 30 min, error at 2 h for `raw_app`; 36 h for Ads and Midtrans), plus Datastream's own stream-health alerts |

**CI per pull request** (GitHub Actions, Workload Identity Federation into a separate `kopikita-data-dev` project):

1. Lint (`sqlfluff` with the BigQuery dialect, `ruff`), unit tests.
2. `dbt build --target ci` into a throwaway dataset `ci_pr_<number>`: models, unit tests, singular tests.
3. Dry-run and run every question in `queries/` against it; fail on errors or on more than 1 GiB scanned.
4. Drop the dataset.

CI cost is cents per run: fixture data is a few hundred rows.

**Parallel-run check (Phase 3 only).** A daily job compares the headline numbers (`exec_kpis_monthly`, `revenue_drivers_monthly` company rows, `customer_health`) between the replica and BigQuery and posts any difference to `#data`.

## 6. Migration plan

| Phase | Work | Who | Effort | Exit criterion |
| --- | --- | --- | --- | --- |
| **0. Prerequisites** | GCP projects (`kopikita-data`, `kopikita-data-dev`), budget alert, IAM. On the primary: logical decoding on (**restart, in a maintenance window**), a replication user, a publication with the PII-free column list, a WAL safety limit (`max_slot_wal_keep_size`) and a disk alert. Confirm the [§9](#9-open-questions) items | App team + analyst | 1 week elapsed, 2–3 app-team days | Datastream connects in dev; a test proves `email` never lands in `raw_app` |
| **1. Land raw data** | Datastream backfill + CDC, Google Ads transfer, Midtrans loader | Analyst | 1–2 weeks | Row counts and order totals in `raw_app` match the replica for 7 days |
| **2. Port the views to dbt** | One model per view, dialect port ([§4](#4-porting-the-sql)), unit and singular tests, CI | Analyst | 2 weeks | All golden and invariant tests pass. Every `analytics` table equals its Stage 1 view on the same data (row-by-row diff) |
| **3. Parallel run** | Second Metabase database (BigQuery) with a copy of the collection; Power BI copy on BigQuery; daily comparison job | Analyst, dashboard owners spot-check | 2–4 weeks elapsed | 14 consecutive days with no unexplained difference; owners sign off |
| **4. Cutover** | Point `sync_questions.py`, `dashboards.py`, Power BI and the PDF report at BigQuery; announce in `#data` | Analyst | 2–3 days | Dashboards on BigQuery; replica path kept for **30 days** as rollback |
| **5. New value** | Status history, ROAS, reconciliation, monthly snapshots ([§3.3](#33-new-data-and-what-it-answers)) | Analyst | Ongoing, 1–2 weeks for the first two | ROAS per city on the C-level dashboard |

**Rollback.** Until the 30 days after cutover end, rollback is reconnecting Metabase and Power BI to the replica and re-running `make sync` from the last Stage 1 commit. The Postgres views stay deployed until then.

**Total:** about 6–10 weeks elapsed for one analyst, most of it in phases 2 and 3.

## 7. Risks

| Risk | Impact | Mitigation |
| --- | --- | --- |
| **Replication slot holds WAL on the primary** when Datastream stalls | Primary disk fills: **checkout outage** | `max_slot_wal_keep_size` caps retained WAL (Postgres invalidates the slot instead of filling the disk; the stream is then recreated and re-backfilled). Alert on slot lag and disk use. Runbook entry before Phase 1 |
| App team renames or drops a column | Datastream schema drift; dbt build fails | dbt source tests and contracts fail loudly in the hourly build; the app-schema CI check (today's `dev_seed.sql`) carries over. Agreement: schema changes to the four tables are announced in `#data` |
| Personal data lands in BigQuery | Privacy breach | Excluded at the publication and the stream; scheduled column-name test on every dataset; BI identities cannot read `raw_*` anyway |
| Cost surprise (a bad query or dashboard scanning raw history) | Bill spike | Budget alerts at USD 50 and 100; per-account daily bytes quota; BI reads small `analytics` tables only; partition `raw_app` tables by change timestamp |
| Numbers differ from Stage 1 (week start, float rounding, time zone) | Loss of trust | Golden tests with unchanged hand-computed answers; row-by-row diff in Phase 2; 14-day parallel run in Phase 3 |
| Freshness drops from "minutes" to "hourly" for marts | Ops sees stale numbers | `orders` and `stock_levels` stay views over raw, so minutes old. Only aggregated marts are hourly; "Data as of" on every dashboard |
| One analyst owns the whole pipeline | Bus factor | Everything in Git with runbooks; managed services only; the app team gets read access to Datastream health |

## 8. Cost

List prices checked in December 2026, rounded. Prices vary by region and change, so check the [BigQuery](https://cloud.google.com/bigquery/pricing) and [Datastream](https://cloud.google.com/datastream/pricing) pages for `asia-southeast2` before approving.

**Volume assumptions:** about 5,000 orders a month (the Olist test data averages this), about 20,000 row changes a month across the four tables, under 1 GiB total in BigQuery after a year.

| Item | Pricing basis | Estimate per month |
| --- | --- | --- |
| Datastream backfill | First 500 GiB a month free | USD 0 (one-off, under 1 GiB) |
| Datastream CDC | Billed per GiB of changes, about USD 1–2 per GiB at the lowest tier | Under USD 2 (well under 1 GiB) |
| BigQuery storage | First 10 GiB free | USD 0 |
| BigQuery queries (on-demand) | First 1 TiB a month free, then about USD 6.25 per TiB; minimum 10 MB per table per query | USD 0–5: hourly builds plus dashboards scan a few hundred GiB at most |
| Google Ads transfer | The connector itself has no charge; storage and queries billed as above | About USD 0 |
| Cloud Run jobs, Cloud Scheduler, Cloud Storage | Seconds of CPU a day | Under USD 5 |
| **Total infrastructure** | | **Under USD 25**; budget alert at USD 50 |

The Metabase VM and the replica are existing Stage 1 costs. The replica can be removed after cutover, which roughly offsets everything above.

**People cost dominates:** 6–10 analyst weeks once, then about 2 hours a week of upkeep (freshness alerts, schema changes, new sources).

## 9. Open questions

Each is answered in Phase 0, before any build work:

1. **Where does the primary run?** Cloud SQL makes logical decoding a database flag. Self-managed Postgres needs `wal_level = logical`. Both need a restart. If the primary is outside GCP, Datastream needs private connectivity or an IP allowlist with SSL.
2. **Does Datastream's backfill honour the column exclusion for `customers`?** CDC follows the publication's column list, but backfill reads the table directly. Prove in dev that `email` never appears in `raw_app`. Fallback: a column-level `GRANT SELECT (id, city, created_at, updated_at)` to the replication user, so the PII columns cannot be read at all.
3. **Midtrans API access:** which endpoints and credentials finance can provide, and the rate limits. Fallback: keep the CSV template as the input and load it from a Drive folder.
4. **Freshness per team:** is hourly enough for ops? (Stock and orders stay minutes-fresh either way.)
5. **Compliance sign-off** on keeping only non-personal data in BigQuery, Jakarta region.
6. **Budget owner** for the GCP billing account and who receives the alerts.

## 10. Alternatives considered

| Option | Why not (for now) |
| --- | --- |
| **Host Stage 1 on GCP as is** (Cloud SQL replica, Metabase on Compute Engine) | Moves the infrastructure but answers no new question. A fine step on its own if leadership only wants "in the cloud" |
| **A second Postgres as the warehouse** (logical replication + loaders into an analytics Postgres) | Cheapest and closest to Stage 1, and viable at this size. Rejected because it needs hand-built loaders for Ads, a server to run and tune, and we would migrate again at the next scale step |
| **Fivetran or Airbyte** instead of Datastream and the transfer service | Fivetran: per-row pricing and one more vendor, for two simple sources. Airbyte self-hosted: a server to operate. Datastream and the transfer service are native, cheap at our volume, and stay in the Jakarta region |
| **Cloud Composer** for orchestration | Minimum cost far above the rest of the design, for one hourly job. Cloud Scheduler + Cloud Run covers it |
| **Snowflake or Databricks** | No advantage at this size, and data would sit outside the GCP project the app team already manages |
| **Keep views (not tables) in BigQuery** | Every dashboard click re-computes from raw and is billed; tables rebuilt hourly are cheaper and faster |

## 11. What does not change

- [`METRICS.md`](../METRICS.md) is still the single definition of every number; a metric changes there and in its model in the same PR.
- The hand-computed golden answers, unchanged.
- Questions stay thin: ratios, shares and growth live in models, and the existing unit tests keep enforcing it.
- One identity per BI tool, no personal data in anything BI can read.
- Dashboards as code: `metabase/dashboards/*.json`, the `.pbip` Power BI project.
- CI runs every question and every data test before merge.
