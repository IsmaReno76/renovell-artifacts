-- Querying the audit log: no index vs index vs projection, over 2,000,000 events.
--
-- Run AFTER append_only.sql, on the same database, as a superuser:
--   psql -X -v ON_ERROR_STOP=1 -d aud -f measure.sql
--
-- The data goes in through the real table, triggers and hash chain included: one
-- INSERT ... SELECT as app_owner, every row hashed and linked by the do_chain trigger.
-- The generator is deterministic (setseed): 10 tenants, 200 actors, 50,000 subjects,
-- each drawn INDEPENDENTLY of the others, so tenant x subject combinations are not
-- correlated. The (tenant, subject) pair queried is taken from an existing row.
-- Every timing runs five times; read the spread, not one number.

\set QUIET on
\pset footer off
\timing off

SET ROLE app_owner;

-- Start from an empty log. Note what it takes: the owner disables the trigger.
ALTER TABLE audit_events DISABLE TRIGGER no_truncate;
TRUNCATE audit_events RESTART IDENTITY;
ALTER TABLE audit_events ENABLE TRIGGER no_truncate;
DROP TABLE IF EXISTS subject_access;
DROP INDEX IF EXISTS idx_subject;

\echo 'Loading 2,000,000 events through the hash-chain trigger...'
SELECT clock_timestamp() AS t0 \gset
SELECT setseed(0.2026) \gset discard_
INSERT INTO audit_events (occurred_at, tenant_id, actor_id, action, subject, payload)
SELECT timestamptz '2026-01-01 00:00:00+00' + g * interval '15 seconds',
       ('00000000-0000-0000-0000-' || lpad((1 + floor(random() * 10))::int::text, 12, '0'))::uuid,
       ('aaaaaaaa-0000-0000-0000-' || lpad((1 + floor(random() * 200))::int::text, 12, '0'))::uuid,
       CASE WHEN random() < 0.9 THEN 'read' ELSE 'export' END,
       'patient:' || (1 + floor(random() * 50000))::int,
       jsonb_build_object('ip', '10.0.' || floor(random() * 256)::int || '.' || floor(random() * 256)::int,
                          'req', left(md5(g::text), 12))
FROM generate_series(1, 2000000) AS g;
SELECT round(extract(epoch FROM clock_timestamp() - :'t0'::timestamptz)) AS load_s \gset
\echo '   loaded in' :load_s 's'
RESET ROLE;
VACUUM ANALYZE audit_events;

\echo
\echo 'The data'
SELECT count(*) AS events, count(DISTINCT tenant_id) AS tenants,
       count(DISTINCT actor_id) AS actors, count(DISTINCT subject) AS subjects,
       count(DISTINCT (tenant_id, subject)) AS tenant_subject_pairs
FROM audit_events;
-- Independence check: if tenant and subject were correlated, each subject would sit
-- in few tenants. Independent draws (40 events per subject on average) put it in
-- 10 * (1 - 0.9^40) = ~9.85 of the 10.
SELECT round(avg(n), 2) AS avg_tenants_per_subject
FROM (SELECT subject, count(DISTINCT tenant_id) AS n FROM audit_events GROUP BY subject) s;
SELECT * FROM chain_check;

-- The question an investigation asks: who accessed this subject, in this tenant.
SELECT tenant_id AS q_tenant, subject AS q_subject FROM audit_events WHERE id = 1000000 \gset
SELECT count(*) AS q_rows FROM audit_events
WHERE tenant_id = :'q_tenant' AND subject = :'q_subject' \gset
\echo 'Queried pair:' :q_tenant :q_subject '->' :q_rows 'events'

-- Runs a query n times under EXPLAIN ANALYZE, one row per run. Execution Time is
-- server-side: no network round trip, no psql.
CREATE FUNCTION pg_temp.runs(q text, n int)
RETURNS TABLE (run int, node text, exec_ms numeric, buf_hit bigint, buf_read bigint)
LANGUAGE plpgsql AS $$
DECLARE p jsonb;
BEGIN
  FOR i IN 1..n LOOP
    EXECUTE 'EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) ' || q INTO p;
    run      := i;
    node     := p->0->'Plan'->>'Node Type';
    exec_ms  := (p->0->>'Execution Time')::numeric;
    buf_hit  := (p->0->'Plan'->>'Shared Hit Blocks')::bigint;
    buf_read := (p->0->'Plan'->>'Shared Read Blocks')::bigint;
    RETURN NEXT;
  END LOOP;
END $$;

\set q_detail 'SELECT occurred_at, actor_id, action FROM audit_events WHERE tenant_id = ''' :q_tenant ''' AND subject = ''' :q_subject ''' ORDER BY occurred_at DESC'
\set q_proj   'SELECT accesses, last_seen, actors FROM subject_access WHERE tenant_id = ''' :q_tenant ''' AND subject = ''' :q_subject ''''

\echo
\echo 'Baseline: the cost of doing nothing (SELECT 1), 5 runs'
SELECT * FROM pg_temp.runs('SELECT 1', 5);

\echo
\echo 'Without index (parallel seq scan), 5 runs'
SELECT * FROM pg_temp.runs(:'q_detail', 5);

SET ROLE app_owner;
CREATE INDEX idx_subject ON audit_events (tenant_id, subject, occurred_at DESC);
RESET ROLE;
ANALYZE audit_events;

\echo
\echo 'With index (tenant_id, subject, occurred_at DESC), 5 runs'
SELECT * FROM pg_temp.runs(:'q_detail', 5);
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF) :q_detail;

-- The projection: what the frequent question needs, one row per (tenant, subject).
SET ROLE app_owner;
CREATE TABLE subject_access AS
  SELECT tenant_id, subject, count(*) AS accesses, max(occurred_at) AS last_seen,
         count(DISTINCT actor_id) AS actors
  FROM audit_events GROUP BY tenant_id, subject;
ALTER TABLE subject_access ADD PRIMARY KEY (tenant_id, subject);
RESET ROLE;
VACUUM ANALYZE subject_access;

\echo
\echo 'Against the projection, 5 runs'
SELECT * FROM pg_temp.runs(:'q_proj', 5);

\echo
\echo 'Sizes'
SELECT pg_size_pretty(pg_total_relation_size('audit_events'))  AS events_total,
       pg_size_pretty(pg_table_size('audit_events'))           AS events_table,
       pg_size_pretty(pg_relation_size('audit_events_pkey'))   AS events_pkey,
       pg_size_pretty(pg_relation_size('idx_subject'))         AS idx_subject,
       round(100.0 * pg_relation_size('idx_subject') / pg_table_size('audit_events'), 1) AS idx_pct_of_table;
SELECT (SELECT count(*) FROM subject_access)                    AS projection_rows,
       pg_size_pretty(pg_total_relation_size('subject_access')) AS projection_total,
       pg_size_pretty(pg_table_size('subject_access'))          AS projection_table,
       pg_size_pretty(pg_indexes_size('subject_access'))        AS projection_pkey,
       round(100.0 * pg_total_relation_size('subject_access') / pg_relation_size('idx_subject'), 1)
                                                                AS projection_pct_of_idx;
SELECT current_setting('shared_buffers') AS shared_buffers,
       current_setting('max_parallel_workers_per_gather') AS parallel_workers,
       split_part(version(), ' ', 2) AS pg;
