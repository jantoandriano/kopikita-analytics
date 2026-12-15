#!/bin/sh
# Push every question from queries/, then every dashboard from metabase/dashboards/, to the
# demo Metabase (same as `make sync`). Needs METABASE_API_KEY in .env.
set -eu
cd "$(dirname "$0")"
docker compose run --rm tools sh -c \
    "python metabase/sync_questions.py && python metabase/dashboards.py import"
