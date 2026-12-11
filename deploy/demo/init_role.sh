#!/bin/sh
# Demo only: create metabase_ro exactly as production does, with the password from .env.
set -e
psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
     -v role_name=metabase_ro -v role_password="$METABASE_RO_PASSWORD" \
     -f /sql/02_readonly_role.sql
