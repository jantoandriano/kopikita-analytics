#!/bin/sh
# Local only: create the BI roles exactly as production does, with a throwaway password.
# metabase_ro for Metabase, powerbi_ro for Power BI Desktop (powerbi/README.md).
set -e
for role in metabase_ro powerbi_ro; do
    psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
         -v role_name="$role" -v role_password=localdev -f /sql/02_readonly_role.sql
done
