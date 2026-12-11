# Runbook

## Add or change a question

1. Write or edit `queries/<name>.sql` with the `-- name / owner / answers / metric` header. Read only from `analytics.*` views.
2. Add the file to `metabase/questions.yml` with its chart type.
3. Run `make check` locally, open a pull request, and let CI run every query.
4. After merge, run `make sync` (or let the `sync` workflow do it).

A question needs a number that no view gives? Add the logic to a view in `db/views/`, not inside the question, and add the metric to `METRICS.md` first.

## Change a metric definition

Change `METRICS.md` and the view in the same pull request, and get the metric owner's approval. Post the change in `#data` with the before/after number for last month, so nobody is surprised.

## Something is wrong

| Symptom | Likely cause | What to do |
| --- | --- | --- |
| Dashboard shows "Query timeout" | Query scans too much for 60 s | Add a date filter, or move the heavy logic into a view with an index on the primary (ask the app team). Do **not** raise the timeout. |
| Numbers look a few minutes old | Replica lag | Open the "Replica lag (ops)" question. Under 60 s is normal. Over 10 minutes: tell the app team; the replica may be undersized. |
| Lag keeps rising on a quiet night | No writes on the primary, so the replay timestamp stops moving | Normal. It resets with the next order. |
| Metabase is down | VM or container stopped | `docker compose -f metabase/docker-compose.yml up -d`. If the VM is gone, restore the latest dump from `backups/` into a new `metabase-db`. |
| "Permission denied for table …" | A question reads a raw table | Rewrite it on an `analytics.*` view. Raw tables are blocked on purpose. |
| App team renamed a column | Views break on the next migration | CI on this repo catches it if `db/dev_seed.sql` follows the app schema. Update the view in the same release as their migration. |

## When to move to Stage 2

Stage 1 is done when any of these happen **every week**, not once:

- Teams show different numbers for the same metric, and the definitions in `METRICS.md` can't settle it, because the data sits in different systems.
- The Monday manual export takes more than an hour, gets skipped, or someone needs it daily.
- You need history the app overwrites ("what was this order's status last Tuesday?").
- Queries hit the 60 s timeout even with good filters, or the replica falls behind during promos.
- More than one or two people write SQL, and reviewing it in this repo becomes a bottleneck.

Stage 2 keeps everything here: the metric definitions become dbt models, and the saved questions point at the warehouse instead of the replica. The design is in [`stage2_gcp.md`](stage2_gcp.md).
