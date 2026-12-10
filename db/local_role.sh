#!/bin/sh
# Local only: create metabase_ro exactly as production does, with a throwaway password.
set -e
psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
     -v metabase_password=localdev -f /sql/02_readonly_role.sql
