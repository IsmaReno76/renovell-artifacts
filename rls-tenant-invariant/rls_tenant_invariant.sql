-- Tenant isolation as a structural property: what PostgreSQL row-level security
-- does and does not guarantee by default.
--
-- Run as a superuser on an EMPTY database (it creates two roles and drops them at the end):
--   createdb rti && psql -X -v ON_ERROR_STOP=1 -d rti -f rls_tenant_invariant.sql
--
-- Every claim is checked by an assertion: if PostgreSQL behaves differently, the script
-- stops with "ASSERTION FAILED" and exit code 3. Verified on PostgreSQL 18.4.

\set QUIET on
\pset footer off

DROP ROLE IF EXISTS rti_owner;
DROP ROLE IF EXISTS rti_app;
-- Neither role is a superuser nor has BYPASSRLS: superusers skip RLS even with FORCE.
CREATE ROLE rti_owner NOSUPERUSER NOBYPASSRLS;
CREATE ROLE rti_app   NOSUPERUSER NOBYPASSRLS;
GRANT CREATE, USAGE ON SCHEMA public TO rti_owner;

SET ROLE rti_owner;
CREATE TABLE equipment (
  id        uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  name      text NOT NULL
);
INSERT INTO equipment (tenant_id, name) VALUES
  ('11111111-1111-1111-1111-111111111111', 'asset A (tenant 1)'),
  ('11111111-1111-1111-1111-111111111111', 'asset B (tenant 1)'),
  ('22222222-2222-2222-2222-222222222222', 'asset C (tenant 2)');
ALTER TABLE equipment ENABLE ROW LEVEL SECURITY;
-- The textbook policy, WITHOUT nullif, to reproduce the failure in section 4.
CREATE POLICY tenant_isolation ON equipment FOR ALL
  USING      (tenant_id = current_setting('app.tenant_id', true)::uuid)
  WITH CHECK (tenant_id = current_setting('app.tenant_id', true)::uuid);
GRANT SELECT, INSERT, UPDATE, DELETE ON equipment TO rti_app;
RESET ROLE;

\echo
\echo '1. ENABLE ROW LEVEL SECURITY does not apply to the table owner'
SELECT relrowsecurity AS rls_enabled, relforcerowsecurity AS rls_forced
FROM pg_class WHERE relname = 'equipment' \gset
\echo '   enabled =' :rls_enabled ', forced =' :rls_forced ' (expected: t, f)'
SELECT NOT :'rls_forced'::boolean AS ok \gset
\if :ok
\else
  \echo 'ASSERTION FAILED: FORCE is on by default'
  DO $$ BEGIN RAISE EXCEPTION 'assertion failed'; END $$;
\endif

SET ROLE rti_owner;
BEGIN;
SELECT set_config('app.tenant_id', '11111111-1111-1111-1111-111111111111', true) \gset discard_
SELECT count(*) AS n FROM equipment \gset
COMMIT;
\echo '   owner, tenant 1 set, no FORCE: sees' :n 'of 3 rows  (expected: 3)'
SELECT :n = 3 AS ok \gset
\if :ok
\else
  \echo 'ASSERTION FAILED'
  DO $$ BEGIN RAISE EXCEPTION 'assertion failed'; END $$;
\endif

ALTER TABLE equipment FORCE ROW LEVEL SECURITY;
BEGIN;
SELECT set_config('app.tenant_id', '11111111-1111-1111-1111-111111111111', true) \gset discard_
SELECT count(*) AS n FROM equipment \gset
COMMIT;
\echo '   owner, tenant 1 set, with FORCE: sees' :n 'of 3 rows  (expected: 2)'
SELECT :n = 2 AS ok \gset
\if :ok
\else
  \echo 'ASSERTION FAILED'
  DO $$ BEGIN RAISE EXCEPTION 'assertion failed'; END $$;
\endif
RESET ROLE;

\echo
\echo '2. set_config(..., true) is local to the transaction'
-- \connect opens a fresh session: nothing is set yet.
\connect
SET ROLE rti_app;
SELECT current_setting('app.tenant_id', true) IS NULL AS is_null \gset
\echo '   fresh connection: setting is NULL =' :is_null ' (expected: t)'
\if :is_null
\else
  \echo 'ASSERTION FAILED'
  DO $$ BEGIN RAISE EXCEPTION 'assertion failed'; END $$;
\endif
SELECT count(*) AS n FROM equipment \gset
\echo '   fresh connection, no tenant:' :n 'rows  (expected: 0)'
SELECT :n = 0 AS ok \gset
\if :ok
\else
  \echo 'ASSERTION FAILED'
  DO $$ BEGIN RAISE EXCEPTION 'assertion failed'; END $$;
\endif

BEGIN;
SELECT set_config('app.tenant_id', '11111111-1111-1111-1111-111111111111', true) \gset discard_
SELECT count(*) AS n FROM equipment \gset
COMMIT;
\echo '   request 1, tenant 1 inside a transaction:' :n 'rows  (expected: 2)'
SELECT :n = 2 AS ok \gset
\if :ok
\else
  \echo 'ASSERTION FAILED'
  DO $$ BEGIN RAISE EXCEPTION 'assertion failed'; END $$;
\endif

SELECT current_setting('app.tenant_id', true) IS NULL AS is_null,
       current_setting('app.tenant_id', true) = '' AS is_empty \gset
\echo '   after COMMIT, same connection: NULL =' :is_null ', empty string =' :is_empty ' (expected: f, t)'
SELECT NOT :'is_null'::boolean AND :'is_empty'::boolean AS ok \gset
\if :ok
\else
  \echo 'ASSERTION FAILED'
  DO $$ BEGIN RAISE EXCEPTION 'assertion failed'; END $$;
\endif

\echo
\echo '3. Plain SET leaks into the next request on a pooled connection'
BEGIN;
SET app.tenant_id = '22222222-2222-2222-2222-222222222222';
COMMIT;
SELECT count(*) AS n FROM equipment \gset
\echo '   next request, which set no tenant, sees' :n 'row of tenant 2  (expected: 1)'
SELECT :n = 1 AS ok \gset
\if :ok
\else
  \echo 'ASSERTION FAILED'
  DO $$ BEGIN RAISE EXCEPTION 'assertion failed'; END $$;
\endif
RESET app.tenant_id;

\echo
\echo '4. Without nullif, the empty string breaks the reused connection'
BEGIN;
SELECT set_config('app.tenant_id', '11111111-1111-1111-1111-111111111111', true) \gset discard_
COMMIT;
\set ON_ERROR_STOP off
SELECT count(*) FROM equipment;
\set ON_ERROR_STOP on
\echo '   (expected above: ERROR:  invalid input syntax for type uuid: "")'
SELECT :'LAST_ERROR_MESSAGE' = 'invalid input syntax for type uuid: ""' AS ok \gset
\if :ok
\else
  \echo 'ASSERTION FAILED: ' :'LAST_ERROR_MESSAGE'
  DO $$ BEGIN RAISE EXCEPTION 'assertion failed'; END $$;
\endif

RESET ROLE;
SET ROLE rti_owner;
DROP POLICY tenant_isolation ON equipment;
CREATE POLICY tenant_isolation ON equipment FOR ALL
  USING      (tenant_id = nullif(current_setting('app.tenant_id', true), '')::uuid)
  WITH CHECK (tenant_id = nullif(current_setting('app.tenant_id', true), '')::uuid);
RESET ROLE;
SET ROLE rti_app;
SELECT count(*) AS n FROM equipment \gset
\echo '   with nullif, same reused connection:' :n 'rows and no error  (expected: 0)'
SELECT :n = 0 AS ok \gset
\if :ok
\else
  \echo 'ASSERTION FAILED'
  DO $$ BEGIN RAISE EXCEPTION 'assertion failed'; END $$;
\endif

\echo
\echo '5. current_setting is STABLE, so the planner evaluates it once per statement'
SELECT provolatile AS v FROM pg_proc WHERE proname = 'current_setting' AND pronargs = 2 \gset
\echo '   provolatile =' :v ' (expected: s)'
SELECT :'v' = 's' AS ok \gset
\if :ok
\else
  \echo 'ASSERTION FAILED'
  DO $$ BEGIN RAISE EXCEPTION 'assertion failed'; END $$;
\endif

RESET ROLE;
DROP TABLE equipment;
REVOKE ALL ON SCHEMA public FROM rti_owner;
DROP ROLE rti_owner;
DROP ROLE rti_app;
SELECT split_part(version(), ' ', 2) AS pg \gset
\echo
\echo 'All assertions passed on PostgreSQL' :pg
