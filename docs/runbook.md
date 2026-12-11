# Runbook

Routine jobs, how to make the common changes, and what to do when something breaks. How the pieces work is in [`HOW_IT_WORKS.md`](../HOW_IT_WORKS.md); commands without `make` are in [`CLAUDE.md`](../CLAUDE.md).

## Routine

| When | Job | How |
| --- | --- | --- |
| Every Monday before 10:00 WIB | Export Midtrans settlements and Google Ads spend | [`manual_exports/README.md`](../manual_exports/README.md) |
| First Monday of the month | Finance reconciles Midtrans settlements with Metabase revenue for the previous month | Same file, "Reconcile monthly" |
| First working days of the month | Executive PDF for the month just ended | `make report MONTH=YYYY-MM`, review the suggested actions, send `reports/out/*.pdf` |
| Daily, a glance | Replica lag | "Replica lag (ops)" question; see the table below |

## Add or change a question

1. Write or edit `queries/<name>.sql` with the `-- name / owner / answers / metric` header.
   - Read only `analytics.*` views.
   - Keep it thin: select, filter, sort, plain sums and counts. Ratios, shares and growth belong in a view.
   - Date windows filter on view columns: `days_ago <= 30`, `months_ago <= 12`, `is_last_complete_month`. Never `now()`, `interval`, `::` or `AT TIME ZONE`.
   - Tests enforce all three rules.
2. Add the file to `metabase/questions.yml` with its chart type.
3. Run `make test` and `make check` locally, open a pull request, and let CI run every query and data test.
4. After merge, run `make sync`. It pushes the questions, then the dashboards. The GitHub `sync` workflow does the same, but only when started by hand from the Actions tab: it does not run on merge until a hosted Metabase exists.

A question needs a number that no view gives? Add the metric to `METRICS.md` first, then the logic to a view in `db/views/`, never inside the question.

## Change a dashboard

Build it in the Metabase UI, then run `make dashboards-export` and open a pull request with the changed `metabase/dashboards/*.json`. Sync overwrites dashboards from Git, so a UI change that is not exported is lost at the next `make sync`. Dashboards may use only questions from `queries/`.

## Change a metric or a view

1. Change `METRICS.md` and the view in `db/views/` in the same pull request, and get the metric owner's approval.
2. Add a new column **at the end** of the view's select list. Production applies the views with `CREATE OR REPLACE`, which cannot rename, reorder or remove columns (see the table below if you must).
3. Run `make datatest`. If a golden test fails because the definition changed on purpose, recompute its expected numbers **by hand** (or in a separate Python script) and update them in the same pull request. Never copy them from the view's output. A new metric gets a new golden test, and an invariant if a rule must hold on any data.
4. After merge, the app team applies the three files in `db/views/` in name order as a migration on the primary. If their migration user is not the one that ran `db/02_readonly_role.sql`, they re-run it for each BI role so new views are readable.
5. Post the change in `#data` with the before and after number for last month, so nobody is surprised.

To see your view change locally without resetting the database (and without losing the local Metabase setup):

```bash
for f in db/views/*.sql; do docker compose exec -T app-db psql -U app -d kopikita -v ON_ERROR_STOP=1 < "$f"; done
```

## Something is wrong

| Symptom | Likely cause | What to do |
| --- | --- | --- |
| Dashboard shows "Query timeout" | The query scans too much for 60 s | Filter by date (`days_ago <= N`, `months_ago <= N`). If it already does, move the heavy work into a view and ask the app team for an index on the primary on the columns it filters or joins on ([performance notes](SCHEMA.md#performance-notes)). Do **not** raise the timeout. |
| Numbers look a few minutes old | Replica lag | Open the "Replica lag (ops)" question. Under 60 s is normal. Over 10 minutes: tell the app team; the replica may be undersized. |
| Lag keeps rising on a quiet night | No writes on the primary, so the replay timestamp stops moving | Normal. It resets with the next order. |
| Last month's revenue changed since yesterday | Order status is current, not frozen: a pending order paid (or refunded) today changes revenue on the day it was **ordered** | Expected. Recent days settle within a few days. The monthly PDF is the frozen number for a month; history of status changes needs Stage 2. |
| The PDF and the dashboard disagree for the same month | The PDF was built on an earlier day; statuses changed since (row above) | Rebuild the PDF for that month and compare. If they still differ, both read the same views, so it is a bug: open an issue with both numbers. |
| Metabase is down | VM or container stopped | `docker compose -f metabase/docker-compose.yml up -d`. If the VM is gone, restore the latest dump from `backups/` into a new `metabase-db`, then `make sync`. |
| A question or dashboard edit made in the Metabase UI disappeared | `make sync` writes Git's version over Metabase (Git wins) | Questions: make the change in the `.sql` file. Dashboards: `make dashboards-export` **before** the next sync. |
| "Permission denied for table …" | A question reads a raw table | Rewrite it on an `analytics.*` view. Raw tables are blocked on purpose. |
| "Permission denied for view …" on a new view | Automatic grants only cover views created by the database user that ran the role script | Re-run `db/02_readonly_role.sql` for each BI role (`-v role_name=…`). It is safe to re-run. |
| Migration fails with "cannot change name of view column" or "cannot drop columns from view" | A view's existing columns were renamed, reordered or removed; `CREATE OR REPLACE` only allows adding columns at the end | Put the existing columns back in order and add new ones at the end. For a real rename or removal: in one migration, `DROP VIEW … CASCADE`, re-apply all three files in `db/views/`, then re-run the role script for each BI role. Tell dashboard owners first. |
| App team renamed a column | Views break on the next migration | CI on this repo catches it if `db/dev_seed.sql` follows the app schema. Update the seed and the view in the same release as their migration. |
| A data test fails (`make datatest` or CI) | **Invariant:** a rule broke on the data (cities no longer add up, a customer has two segments). **Golden:** a formula changed | Read the rows the test returns; they show where. A golden failure after an intended definition change: update the expected numbers by hand (see above). Otherwise, fix the view, not the test. |
| Power BI refresh fails with `too many connections for role "powerbi_ro"` | Power BI loads tables in parallel; the role allows 10 connections | In Power BI Desktop: Options → Global → Data Load → maximum simultaneous evaluations 2; Current file → Data Load → parallel loading of tables: One. Keep the limit. |
| A Dependabot pull request fails CI | A new version of a tool changed behaviour (often `ruff format` style or a new sqlfluff rule) | Fix the code in that pull request so CI passes, or close it and pin the old version for now. Never merge it red. |
| My view change does not show up locally | The Docker init scripts run only on an empty volume | Re-apply the views with the loop under [Change a metric or a view](#change-a-metric-or-a-view). `make down && make up` also works, but deletes the local Metabase account and API key. |
| The Monday export was skipped | Manual step forgotten | Export both weeks next Monday; the ROAS sheet catches up. If it keeps happening, that is a Stage 2 signal (below). |

## When to move to Stage 2

Stage 1 is done when any of these happen **every week**, not once:

- Teams show different numbers for the same metric, and the definitions in `METRICS.md` can't settle it, because the data sits in different systems.
- The Monday manual export takes more than an hour, gets skipped, or someone needs it daily.
- You need history the app overwrites ("what was this order's status last Tuesday?").
- Queries hit the 60 s timeout even with good filters, or the replica falls behind during promos.
- More than one or two people write SQL, and reviewing it in this repo becomes a bottleneck.

The most likely first signal is marketing asking for weekly ROAS per city: it needs ad spend joined to app revenue, which Stage 1 cannot do.

Stage 2 keeps everything here: the metric definitions become dbt models, and dashboards keep the same `analytics` names and columns, read from the warehouse instead of the replica. The design, with a phased plan, is in [`stage2_gcp.md`](stage2_gcp.md). Its slowest step is turning on logical decoding on the primary, which needs a restart, so schedule it in a maintenance window before the build starts.
