#!/bin/sh
# Reload the Olist data so the newest order is always within the last week.
# The loader shifts dates once, at load time; without this, "last 30 days" slowly empties.
# Run nightly from cron (README.md). Takes about 15 s; queries wait for it, nothing breaks.
set -eu
cd "$(dirname "$0")"
docker compose run --rm tools
