# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repo is

Stage 1 analytics for KopiKita: no warehouse, no pipelines. Metabase reads a **read replica** of the app Postgres as the read-only role `metabase_ro`, which can only see the `analytics` schema (views). Metric logic lives in those views; Metabase questions are `.sql` files in Git pushed to Metabase by a script.

Read before changing SQL or metrics:
- [docs/SCHEMA.md](docs/SCHEMA.md) — tables, views, joins, column meanings, what the data cannot answer.
- [METRICS.md](METRICS.md) — the agreed metric definitions. A metric changes here and in its view in the same PR.
- [HOW_IT_WORKS.md](HOW_IT_WORKS.md) — data flow, guardrails, sync and CI internals. [docs/runbook.md](docs/runbook.md) — incidents and Stage 2 signals.
- [README.md](README.md) is the portfolio page (case study, short). Operating instructions go in [docs/team_guide.md](docs/team_guide.md).

## Commands

Python 3.11+, dependencies in a venv (`pip install -r requirements.txt`; the PDF report also needs `reports/requirements.txt`). `make` targets load `.env` automatically; without `make` (e.g. plain Windows), load `.env` into the environment first and run the Python commands directly.

| Task | make | Direct |
| --- | --- | --- |
| Fresh clone to full demo (stack, Metabase setup, questions, dashboards) | `make demo` | `docker compose up -d` then `python scripts/demo.py` (`OLIST_DIR=<folder>` for Olist) |
| Local Postgres (dummy data) + Metabase | `make up` | `docker compose up -d` (`app-db` only: `docker compose up -d app-db`) |
| Reset local DB (re-runs seed, views, role) | `make down && make up` | `docker compose down -v` then up |
| Run every query as `metabase_ro` | `make check` | `python scripts/check_queries.py "postgresql://metabase_ro:localdev@localhost:5432/kopikita"` |
| Data tests (invariants + golden fixtures in a scratch DB) | `make datatest` | `python scripts/run_data_tests.py --ro-dsn "postgresql://metabase_ro:localdev@localhost:5432/kopikita" --admin-dsn "postgresql://app:localdev@localhost:5432/kopikita"` |
| Unit tests | `make test` | `pytest -q` |
| Single test | | `pytest tests/test_sync_questions.py::test_payload_is_a_native_question -q` |
| Lint (same as CI) | `make lint` | `sqlfluff lint queries db/views tests/sql`, `ruff check .`, `ruff format --check .`, `python metabase/sync_questions.py --dry-run` |
| Push questions, then dashboards, to Metabase | `make sync` | `python metabase/sync_questions.py`, `python metabase/dashboards.py import` (needs `METABASE_URL`, `METABASE_API_KEY`) |
| Write UI dashboard changes to Git | `make dashboards-export` | `python metabase/dashboards.py export` |
| Load realistic data (Olist, local only) | | `python scripts/load_olist.py <folder with Olist CSVs>`; back to dummy data: `--restore-dummy` |
| Public portfolio demo on a VM (Olist, public links, HTTPS) | | see `deploy/demo/README.md`: `docker compose up -d`, `./refresh.sh`, `./sync.sh` in `deploy/demo/` |
| Monthly executive PDF | `make report MONTH=2026-11` | `python reports/build_exec_report.py --month 2026-11 [--dsn ...]` → `reports/out/` |

Local connection strings: admin `postgresql://app:localdev@localhost:5432/kopikita`, read-only `postgresql://metabase_ro:localdev@localhost:5432/kopikita`. Inside Docker, Metabase reaches Postgres at host `app-db`. The local Metabase port is `METABASE_PORT` in `.env` (default 3000). The Docker init scripts run only on an empty volume, so after editing `db/*.sql` reset with `down -v`.

## Architecture

```
public.* (app tables, PII, owned by app team)
   └─> analytics.* views (db/views/: 01_staging → 02_metrics → 03_serving)  ← only thing metabase_ro can SELECT
         └─> queries/*.sql  ──sync_questions.py──>  Metabase cards  ──dashboards.py──>  dashboards (metabase/dashboards/*.json)
                     └─> scripts/check_queries.py (CI)     reports/build_exec_report.py (PDF)
```

- **`analytics.orders` is the root view.** It defines `is_paid` (`status = 'paid'`), `order_date_wib` (UTC → Asia/Jakarta) and `days_ago` (0 = today in WIB). Every other order-based view builds on it, so changing those rules changes every number.
- **Views are layered like dbt models**, one file per layer, applied in name order: `01_staging.sql` (one view per app table; the only file that may read `public.*`, enforced by a test), `02_metrics.sql` (metric views from METRICS.md), `03_serving.sql` (final numbers per dashboard). A view reads its own layer or lower layers only.
- **Views run with their owner's privileges**, which is how `metabase_ro` reads views without any grant on `public` tables. `db/02_readonly_role.sql` sets the guardrails (read-only transactions, 60 s timeout, 10 connections) and is idempotent; it is applied on the primary and replicates. It creates one role per BI tool: `-v role_name=<tool>_ro -v role_password=...` (default `metabase_ro`; `-v metabase_password=` still works).
- **Views and the role are applied on the primary** by the app team's migrations, never on the replica. All views are `CREATE OR REPLACE`, so a new column goes at the end of a view (Postgres cannot reorder or rename view columns in place).
- **`db/dev_seed.sql` is the CI contract with the app schema.** It must mirror the app's real table definitions; CI builds seed → views → role, then runs every query as `metabase_ro` and asserts it cannot read `public.customers`.

### Saved questions and sync

- Each `queries/<key>.sql` starts with a header: `-- name:`, `-- owner:`, `-- answers:` (required), `-- metric:`, `-- note:` (optional). Header parsing stops at the first non-comment line.
- Dashboard filters use Metabase syntax, always optional: `[[AND coalesce(city, 'Unknown') = {{city}}]]`. Sync sends each `{{name}}` as a text template tag; `check_queries.py` runs such queries with and without the filter; a test fails if a `{{tag}}` is outside `[[ ]]`.
- Every query file must also be listed in `metabase/questions.yml` with its `display` type, or sync and CI fail.
- Queries must not mention `public.` (enforced by `tests/test_sync_questions.py`). Column aliases with spaces like `"Revenue (IDR)"` are deliberate Metabase labels; sqlfluff rules for them are disabled in `.sqlfluff`.
- `sync_questions.py` matches cards by the marker `source: queries/<key>.sql` in the card description, only inside the configured collection. Git wins: name, SQL, display and (empty) visualization settings are overwritten on every sync. Renaming a file creates a new card; deleting a file does not delete its card.
- Dashboards are designed in the UI and stored in `metabase/dashboards/<key>.json` (`dashboards.py export` / `import`). The JSON is id-free: cards by query key, links as `dashboard://<key>`, matched by the marker `source: metabase/dashboards/<key>.json`. Import overwrites the dashboard (Git wins), so export after UI changes. Dashboards may only use questions from `queries/`.
- `.github/workflows/sync.yml` is manual-only (`workflow_dispatch`) until a hosted Metabase exists; its commented `push` trigger runs the sync on merge to `main` when `queries/**` or `metabase/questions.yml` change.

## Rules when writing SQL here

- Questions in `queries/` stay thin: select, filter, sort, plain sums/counts. Ratios, shares, growth and period comparisons go into a serving view in `db/views/03_serving.sql` (`tests/test_sync_questions.py` fails on `/`, `nullif(`, `lag(` and similar in a question). This keeps the numbers identical in any BI tool ([docs/bi_tools.md](docs/bi_tools.md)). The PDF report follows the same rule: every number comes from a serving view, and `tests/test_report.py` checks its SQL.

- Read `analytics.*` only; revenue = paid orders only; group by `order_date_wib`, never `ordered_at::date`.
- A number no view provides goes into a view in `db/views/` (and `METRICS.md` first), not into a question's SQL.
- Questions use no database-specific SQL, so they survive a move to a warehouse: date windows filter on view columns (`days_ago <= 30`, `months_ago <= 12`, `is_last_complete_month`), never `now()`, `interval`, `::` or `AT TIME ZONE` (`tests/test_sync_questions.py` enforces it; `ops_replica_lag.sql` is the one exception). Double-quoted column labels are the only dialect detail left.
- Never expose `email`, `phone` or `address_line` in a view.
- Do not raise the 60 s statement timeout to fix a slow query; add a date filter or ask for an index on the primary.
- Avoid the orders × order_items fan-out: sum `orders.total_idr` and item lines in separate subqueries.
- A new or changed metric view gets data tests in `tests/sql/`: an invariant if a rule must hold on any data, and a golden test whose expected numbers were computed independently (by hand or in Python), never copied from the view's own output. Each test file starts with `-- test:` and returns rows only on failure; fixture dates are relative to today.

## Tooling notes

- Dependencies are pinned exactly (`requirements.txt`, `reports/requirements.txt`) and GitHub Actions by commit SHA; Dependabot proposes monthly grouped upgrades. Upgrade a tool by changing its pin, not by loosening it.
- Ruff: line length 100, rules `E,F,I,B,UP`, target py311; CI runs `ruff check .` and `ruff format --check .` over the whole repo, including `reports/`.
- pytest config sets `pythonpath = ["metabase", "scripts"]`, so tests import `sync_questions` directly.
- Generated PDFs in `reports/out/` and `.env` are git-ignored; manual export CSVs in `manual_exports/` are ignored except the `*_template.csv` files.
