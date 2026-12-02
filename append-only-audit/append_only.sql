-- Append-only audit log on PostgreSQL, and the three ways it falls.
--
-- Run as a superuser on an EMPTY database. It creates two roles (app_owner, app_runtime,
-- neither a superuser) and runs every statement as one of them via SET ROLE; only the
-- session_replication_role check runs as superuser, on purpose.
--   createdb aud && psql -X -v ON_ERROR_STOP=1 -d aud -f append_only.sql
--
-- Every result in the article comes from this file (and from measure.sql for the 2M-row
-- figures). The data is fixed (UUIDs, timestamps, payloads), so the hashes it prints are
-- reproducible. Every claim is checked by an assertion: if PostgreSQL behaves
-- differently, the script stops with "ASSERTION FAILED" and exit code 3.
-- The schema and the roles are left in place for measure.sql; teardown is in the README.

\set QUIET on
\pset footer off

DROP ROLE IF EXISTS app_runtime;
DROP ROLE IF EXISTS app_owner;
CREATE ROLE app_owner   NOSUPERUSER;   -- runs the migrations, owns the table
CREATE ROLE app_runtime NOSUPERUSER;   -- what the application connects as
GRANT CREATE, USAGE ON SCHEMA public TO app_owner;

-- Helper: run a statement and report what PostgreSQL said, without aborting the script.
-- SECURITY INVOKER (the default): it runs with the privileges of whoever calls it.
CREATE FUNCTION attempt(stmt text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE n bigint;
BEGIN
  EXECUTE stmt;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN upper(split_part(stmt, ' ', 1)) || ' ' || n;
EXCEPTION WHEN others THEN
  RETURN 'ERROR: ' || SQLERRM;
END $$;

CREATE FUNCTION expect(ok boolean, what text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', what; END IF;
END $$;

SET ROLE app_owner;

CREATE TABLE audit_events (
  id          bigserial PRIMARY KEY,
  -- clock_timestamp(), NOT now(): now() returns the transaction start time, so ten
  -- events in one transaction share a timestamp and their real order is lost.
  occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  tenant_id   uuid NOT NULL,
  actor_id    uuid NOT NULL,
  action      text NOT NULL,
  subject     text NOT NULL,
  payload     jsonb NOT NULL DEFAULT '{}'::jsonb,
  prev_hash   bytea,
  this_hash   bytea
);

-- ── Defence 3, part 1: the hash chain ────────────────────────────────────────
-- Created first so that every row ever inserted is chained; attacked last.
--
-- The hash covers EVERY column of the event plus the previous hash, as a JSON array.
-- The array matters: plain concatenation is ambiguous ('read' || 'patient:3' is the
-- same bytes as 'readpatient:' || '3'), the JSON encoding is not. occurred_at goes in
-- as UTC so the hash does not depend on the session's TimeZone.
CREATE FUNCTION event_hash(e audit_events) RETURNS bytea
LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
  SELECT sha256(convert_to(jsonb_build_array(
           e.id, e.tenant_id, e.actor_id, e.action, e.subject,
           e.occurred_at AT TIME ZONE 'UTC', e.payload, encode(e.prev_hash, 'hex')
         )::text, 'UTF8'))
$$;

-- Links each new row to the last one. Assumes inserts are serialized (one writer, or a
-- lock around the insert): two concurrent inserts can link to the same predecessor,
-- and chain_check then reports the fork as broken. It fails loud, not silent.
CREATE FUNCTION chain() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  SELECT this_hash INTO NEW.prev_hash FROM audit_events ORDER BY id DESC LIMIT 1;
  NEW.prev_hash := coalesce(NEW.prev_hash, '\x00');   -- genesis
  NEW.this_hash := event_hash(NEW);
  RETURN NEW;
END $$;

CREATE TRIGGER do_chain BEFORE INSERT ON audit_events
  FOR EACH ROW EXECUTE FUNCTION chain();

-- Internal verification. Each row must (1) hash to its own this_hash and (2) point, in
-- prev_hash, at the this_hash of the row before it by id (the first row, at genesis).
-- (2) is what catches a deleted row. Detects tampering ONLY if the chain was not
-- recomputed afterwards.
CREATE VIEW chain_check AS
WITH c AS (
  SELECT this_hash, prev_hash, event_hash(e) AS expected,
         CASE WHEN row_number() OVER w = 1 THEN '\x00'::bytea
              ELSE lag(this_hash) OVER w END AS linked_to
  FROM audit_events e
  WINDOW w AS (ORDER BY id)
)
SELECT count(*) AS rows,
       count(*) FILTER (WHERE this_hash IS DISTINCT FROM expected
                           OR prev_hash IS DISTINCT FROM linked_to) AS broken
FROM c;

-- ── The head of the chain. THIS is what has to be published outside. ─────────
CREATE VIEW chain_head AS
SELECT id, occurred_at, encode(this_hash, 'hex') AS head
FROM audit_events ORDER BY id DESC LIMIT 1;

-- Verification against a published anchor (id + head). Rows up to that id are
-- tamper-evident: altering or deleting any of them either breaks the chain (if not
-- recomputed) or changes the hash stored at the anchored id (if recomputed). Rows
-- AFTER the anchor are not covered: the window of undetectable tampering is the
-- interval between publications.
CREATE FUNCTION anchor_check(anchor_id bigint, anchor_head text)
RETURNS TABLE (rows bigint, broken bigint, anchor text) LANGUAGE sql STABLE AS $$
  SELECT c.rows, c.broken,
         CASE WHEN EXISTS (SELECT 1 FROM audit_events
                           WHERE id = anchor_id AND encode(this_hash, 'hex') = anchor_head)
              THEN 'matches' ELSE 'DIFFERS' END
  FROM chain_check c
$$;

-- ── Defence 1: grants ────────────────────────────────────────────────────────
GRANT INSERT, SELECT ON audit_events TO app_runtime;
GRANT USAGE ON SEQUENCE audit_events_id_seq TO app_runtime;
-- Works against app_runtime. Does NOT work against the owner: the owner lives
-- above table privileges. The application must connect as a non-owner role.
RESET ROLE;

\echo
\echo '1. Defence 1, grants. As app_runtime:'
SET ROLE app_runtime;
SELECT attempt($$INSERT INTO audit_events (occurred_at, tenant_id, actor_id, action, subject, payload) VALUES
  ('2026-11-02 09:00:00+00', '11111111-1111-1111-1111-111111111111', 'aaaaaaaa-0000-0000-0000-000000000001', 'read',   'patient:1', '{"ip": "10.0.0.7"}'),
  ('2026-11-02 09:05:00+00', '11111111-1111-1111-1111-111111111111', 'aaaaaaaa-0000-0000-0000-000000000001', 'read',   'patient:2', '{"ip": "10.0.0.7"}'),
  ('2026-11-02 09:10:00+00', '11111111-1111-1111-1111-111111111111', 'aaaaaaaa-0000-0000-0000-000000000002', 'read',   'patient:3', '{"ip": "10.0.0.9"}'),
  ('2026-11-02 09:15:00+00', '11111111-1111-1111-1111-111111111111', 'aaaaaaaa-0000-0000-0000-000000000002', 'export', 'patient:2', '{"ip": "10.0.0.9"}'),
  ('2026-11-02 09:20:00+00', '11111111-1111-1111-1111-111111111111', 'aaaaaaaa-0000-0000-0000-000000000001', 'read',   'patient:4', '{"ip": "10.0.0.7"}')$$) AS r_ins,
       attempt($$UPDATE audit_events SET action = 'rewritten' WHERE id = 1$$) AS r_upd,
       attempt($$DELETE FROM audit_events WHERE id = 1$$) AS r_del,
       attempt($$TRUNCATE audit_events$$) AS r_trunc \gset
\echo '   INSERT   ->' :r_ins
\echo '   UPDATE   ->' :r_upd
\echo '   DELETE   ->' :r_del
\echo '   TRUNCATE ->' :r_trunc
SELECT expect(:'r_ins' = 'INSERT 5'
          AND :'r_upd'   = 'ERROR: permission denied for table audit_events'
          AND :'r_del'   = 'ERROR: permission denied for table audit_events'
          AND :'r_trunc' = 'ERROR: permission denied for table audit_events',
              'app_runtime can only insert') \gset discard_
RESET ROLE;

\echo
\echo '   As app_owner, same table, same grants:'
SET ROLE app_owner;
BEGIN;
SELECT attempt($$UPDATE audit_events SET action = 'rewritten' WHERE id = 1$$) AS r_upd \gset
SELECT action AS v FROM audit_events WHERE id = 1 \gset
\echo '   UPDATE   ->' :r_upd
\echo '   value now:' :v
SELECT expect(:'r_upd' = 'UPDATE 1' AND :'v' = 'rewritten', 'grants do not stop the owner') \gset discard_
ROLLBACK;
RESET ROLE;

-- ── Defence 2: triggers ──────────────────────────────────────────────────────
SET ROLE app_owner;
CREATE FUNCTION deny_mutation() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN RAISE EXCEPTION 'audit_events is append-only'; END $$;

CREATE TRIGGER no_update BEFORE UPDATE OR DELETE ON audit_events
  FOR EACH ROW EXECUTE FUNCTION deny_mutation();
CREATE TRIGGER no_truncate BEFORE TRUNCATE ON audit_events
  FOR EACH STATEMENT EXECUTE FUNCTION deny_mutation();

-- The owner defeats this in two statements, DISABLE and then the UPDATE itself:
--   ALTER TABLE audit_events DISABLE TRIGGER no_update;
--   UPDATE ...;
-- (a third, ENABLE TRIGGER, only puts it back so nobody notices).
-- So the trigger guards against accidents, not against intent.

\echo
\echo '2. Defence 2, trigger. As app_owner:'
SELECT attempt($$UPDATE audit_events SET action = 'rewritten' WHERE id = 1$$) AS r_upd,
       attempt($$DELETE FROM audit_events WHERE id = 1$$) AS r_del,
       attempt($$TRUNCATE audit_events$$) AS r_trunc \gset
\echo '   UPDATE   ->' :r_upd
\echo '   DELETE   ->' :r_del
\echo '   TRUNCATE ->' :r_trunc
SELECT expect(:'r_upd' = 'ERROR: audit_events is append-only'
          AND :'r_del' = 'ERROR: audit_events is append-only'
          AND :'r_trunc' = 'ERROR: audit_events is append-only', 'the trigger stops the owner') \gset discard_

\echo
\echo '   The owner disables its own trigger:'
BEGIN;
ALTER TABLE audit_events DISABLE TRIGGER no_update;
SELECT attempt($$UPDATE audit_events SET action = 'bypassed' WHERE id = 1$$) AS r_upd \gset
ALTER TABLE audit_events ENABLE TRIGGER no_update;
SELECT action AS v FROM audit_events WHERE id = 1 \gset
\echo '  ' :r_upd
\echo '   value now:' :v
SELECT expect(:'r_upd' = 'UPDATE 1' AND :'v' = 'bypassed', 'the owner bypasses the trigger') \gset discard_
ROLLBACK;

\echo
\echo '   session_replication_role = replica, as app_owner:'
SELECT attempt($$SET session_replication_role = replica$$) AS r_srr \gset
\echo '  ' :r_srr
SELECT expect(:'r_srr' = 'ERROR: permission denied to set parameter "session_replication_role"',
              'the owner cannot set session_replication_role') \gset discard_
RESET ROLE;

\echo '   session_replication_role = replica, as superuser:'
BEGIN;
SET LOCAL session_replication_role = replica;
SELECT attempt($$UPDATE audit_events SET action = 'bypassed' WHERE id = 1$$) AS r_upd \gset
\echo '  ' :r_upd '(the trigger did not fire)'
SELECT expect(:'r_upd' = 'UPDATE 1', 'a superuser silences every trigger') \gset discard_
ROLLBACK;

-- ── Defence 3, part 2: attacking the chain ───────────────────────────────────
\echo
\echo '3. Defence 3, hash chain. Untouched log:'
SELECT rows, broken FROM chain_check \gset
\echo '   rows:' :rows 'broken:' :broken
SELECT expect(:rows = 5 AND :broken = 0, 'the untouched chain verifies') \gset discard_

-- Publish the head: in real life this value leaves the system (mail, another provider,
-- a timestamping service). Here it goes into psql variables the "attacker" never touches.
SELECT id AS anchor_id, head AS anchor_head FROM chain_head \gset
\echo '   published head: id' :anchor_id ':' :anchor_head

SET ROLE app_owner;
-- What the owner writes to recompute the chain after altering a row. Nine lines.
CREATE FUNCTION recompute_chain() RETURNS void LANGUAGE plpgsql AS $$
DECLARE r audit_events; prev bytea := '\x00';
BEGIN
  FOR r IN SELECT * FROM audit_events ORDER BY id LOOP
    r.prev_hash := prev;
    prev := event_hash(r);
    UPDATE audit_events SET prev_hash = r.prev_hash, this_hash = prev WHERE id = r.id;
  END LOOP;
END $$;

\echo
\echo '   Each scenario runs as app_owner, with no_update disabled, and is rolled back.'
\echo '   detected = broken > 0, or the hash at the anchored id no longer matches.'
\echo

-- Untampered: must pass.
BEGIN;
SELECT 'untampered' AS scenario, * FROM anchor_check(:anchor_id, :'anchor_head') \gset s_
\echo '  ' :s_scenario '-> rows:' :s_rows 'broken:' :s_broken 'anchor:' :s_anchor
SELECT expect(:s_broken = 0 AND :'s_anchor' = 'matches', 'untampered log passes') \gset discard_
ROLLBACK;

-- Each tamper, without recomputing: the chain itself must catch it.
BEGIN;
ALTER TABLE audit_events DISABLE TRIGGER no_update;
UPDATE audit_events SET subject = 'patient:9' WHERE id = 3;
SELECT * FROM anchor_check(:anchor_id, :'anchor_head') \gset s_
\echo '   row 3 subject changed       -> rows:' :s_rows 'broken:' :s_broken 'anchor:' :s_anchor
SELECT expect(:s_broken > 0, 'subject change detected') \gset discard_
ROLLBACK;

BEGIN;
ALTER TABLE audit_events DISABLE TRIGGER no_update;
UPDATE audit_events SET occurred_at = occurred_at + interval '1 hour' WHERE id = 3;
SELECT * FROM anchor_check(:anchor_id, :'anchor_head') \gset s_
\echo '   row 3 occurred_at changed   -> rows:' :s_rows 'broken:' :s_broken 'anchor:' :s_anchor
SELECT expect(:s_broken > 0, 'occurred_at change detected') \gset discard_
ROLLBACK;

BEGIN;
ALTER TABLE audit_events DISABLE TRIGGER no_update;
UPDATE audit_events SET payload = '{"ip": "10.0.0.1"}' WHERE id = 3;
SELECT * FROM anchor_check(:anchor_id, :'anchor_head') \gset s_
\echo '   row 3 payload changed       -> rows:' :s_rows 'broken:' :s_broken 'anchor:' :s_anchor
SELECT expect(:s_broken > 0, 'payload change detected') \gset discard_
ROLLBACK;

BEGIN;
ALTER TABLE audit_events DISABLE TRIGGER no_update;
-- Same bytes under plain concatenation: 'read'||'patient:3' = 'readpatient:'||'3'.
UPDATE audit_events SET action = 'readpatient:', subject = '3' WHERE id = 3;
SELECT * FROM anchor_check(:anchor_id, :'anchor_head') \gset s_
\echo '   row 3 field boundary moved  -> rows:' :s_rows 'broken:' :s_broken 'anchor:' :s_anchor
SELECT expect(:s_broken > 0, 'field boundary shift detected') \gset discard_
ROLLBACK;

BEGIN;
ALTER TABLE audit_events DISABLE TRIGGER no_update;
DELETE FROM audit_events WHERE id = 3;
SELECT * FROM anchor_check(:anchor_id, :'anchor_head') \gset s_
\echo '   row 3 deleted               -> rows:' :s_rows 'broken:' :s_broken 'anchor:' :s_anchor
SELECT expect(:s_broken > 0, 'deleted row detected') \gset discard_
ROLLBACK;

-- Tamper AND recompute: internal verification passes, only the anchor catches it.
\echo
BEGIN;
ALTER TABLE audit_events DISABLE TRIGGER no_update;
UPDATE audit_events SET action = 'hidden' WHERE id = 3;
SELECT rows AS b_rows, broken AS b_broken FROM chain_check \gset
\echo '   row 3 action -> hidden      -> rows:' :b_rows 'broken:' :b_broken
SELECT expect(:b_broken = 1, 'altered row breaks the chain') \gset discard_
SELECT recompute_chain() \gset discard_
SELECT * FROM anchor_check(:anchor_id, :'anchor_head') \gset s_
SELECT head AS now_head FROM chain_head \gset
\echo '   ... and chain recomputed    -> rows:' :s_rows 'broken:' :s_broken 'anchor:' :s_anchor
\echo
SELECT id, action, subject FROM audit_events ORDER BY id;
\echo '   head published:' :anchor_head
\echo '   head now:      ' :now_head
SELECT expect(:s_broken = 0 AND :'s_anchor' = 'DIFFERS', 'recomputed chain: only the anchor detects it') \gset discard_
ROLLBACK;

BEGIN;
ALTER TABLE audit_events DISABLE TRIGGER no_update;
DELETE FROM audit_events WHERE id = 3;
SELECT recompute_chain() \gset discard_
SELECT * FROM anchor_check(:anchor_id, :'anchor_head') \gset s_
\echo '   row 3 deleted + recomputed  -> rows:' :s_rows 'broken:' :s_broken 'anchor:' :s_anchor
SELECT expect(:s_broken = 0 AND :'s_anchor' = 'DIFFERS', 'deleted + recomputed: anchor detects it') \gset discard_
ROLLBACK;

-- The window: a row written AFTER the published head is not covered by it.
BEGIN;
INSERT INTO audit_events (occurred_at, tenant_id, actor_id, action, subject, payload) VALUES
  ('2026-11-02 09:25:00+00', '11111111-1111-1111-1111-111111111111', 'aaaaaaaa-0000-0000-0000-000000000002', 'read', 'patient:5', '{"ip": "10.0.0.9"}');
ALTER TABLE audit_events DISABLE TRIGGER no_update;
UPDATE audit_events SET action = 'hidden' WHERE id = 6;
SELECT recompute_chain() \gset discard_
SELECT * FROM anchor_check(:anchor_id, :'anchor_head') \gset s_
\echo '   row 6 (after the anchor) altered + recomputed -> rows:' :s_rows 'broken:' :s_broken 'anchor:' :s_anchor '(NOT detected)'
SELECT expect(:s_broken = 0 AND :'s_anchor' = 'matches', 'tampering after the anchor goes undetected') \gset discard_
ROLLBACK;

DROP FUNCTION recompute_chain();
RESET ROLE;

SELECT split_part(version(), ' ', 2) AS pg \gset
\echo
\echo 'All assertions passed on PostgreSQL' :pg
