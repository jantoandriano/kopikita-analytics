-- Read-only role for Metabase. Run once on the PRIMARY as an admin; roles replicate.
-- Pass the password from your secret manager:
--   psql "$PRIMARY_ADMIN_URL" -v metabase_password="$METABASE_RO_PASSWORD" -f db/02_readonly_role.sql

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'metabase_ro') THEN
        CREATE ROLE metabase_ro LOGIN;
    END IF;
END
$$;

ALTER ROLE metabase_ro PASSWORD :'metabase_password';

-- Guardrails: even a runaway query stops after 60 s, and nothing can be written.
ALTER ROLE metabase_ro SET statement_timeout = '60s';
ALTER ROLE metabase_ro SET idle_in_transaction_session_timeout = '5min';
ALTER ROLE metabase_ro SET default_transaction_read_only = on;
ALTER ROLE metabase_ro CONNECTION LIMIT 10;

-- Views only. No access to raw tables, so personal data (email, phone, address) stays out.
REVOKE ALL ON SCHEMA public FROM metabase_ro;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM metabase_ro;
GRANT USAGE ON SCHEMA analytics TO metabase_ro;
GRANT SELECT ON ALL TABLES IN SCHEMA analytics TO metabase_ro;
ALTER DEFAULT PRIVILEGES IN SCHEMA analytics GRANT SELECT ON TABLES TO metabase_ro;
