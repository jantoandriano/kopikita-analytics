-- Read-only role for one BI tool. Run once per tool on the PRIMARY as an admin; roles replicate.
-- One role per tool (metabase_ro, tableau_ro, powerbi_ro...) shows which tool runs which query,
-- and lets you switch one tool off without touching the others. Every role gets the same rules.
-- Pass the password from your secret manager:
--   psql "$PRIMARY_ADMIN_URL" -v metabase_password="$METABASE_RO_PASSWORD" -f db/02_readonly_role.sql
--   psql "$PRIMARY_ADMIN_URL" -v role_name=tableau_ro -v role_password="$TABLEAU_RO_PASSWORD" \
--        -f db/02_readonly_role.sql
-- role_name defaults to metabase_ro; metabase_password is accepted as the password for it.

\if :{?role_name}
\else
    \set role_name metabase_ro
\endif
\if :{?role_password}
\elif :{?metabase_password}
    \set role_password :metabase_password
\else
    DO $$ BEGIN RAISE EXCEPTION 'pass the password with -v role_password=...'; END $$;
\endif

SELECT format('CREATE ROLE %I LOGIN', :'role_name')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'role_name') \gexec

ALTER ROLE :"role_name" PASSWORD :'role_password';

-- Guardrails: even a runaway query stops after 60 s, and nothing can be written.
ALTER ROLE :"role_name" SET statement_timeout = '60s';
ALTER ROLE :"role_name" SET idle_in_transaction_session_timeout = '5min';
ALTER ROLE :"role_name" SET default_transaction_read_only = on;
ALTER ROLE :"role_name" CONNECTION LIMIT 10;

-- Views only. No access to raw tables, so personal data (email, phone, address) stays out.
REVOKE ALL ON SCHEMA public FROM :"role_name";
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM :"role_name";
GRANT USAGE ON SCHEMA analytics TO :"role_name";
GRANT SELECT ON ALL TABLES IN SCHEMA analytics TO :"role_name";
ALTER DEFAULT PRIVILEGES IN SCHEMA analytics GRANT SELECT ON TABLES TO :"role_name";
