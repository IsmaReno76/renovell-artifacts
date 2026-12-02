# Append-only audit log · PostgreSQL 18

Companion artifact for the article [*An Append-Only Log Is Not a Log: It Is Your Only Version of Events*](https://renovell.com/en/blog/append-only-audit-log) (in Spanish: [*Un registro append-only no es un log: es tu única versión de la verdad*](https://renovell.com/es/blog/registro-append-only-auditoria)).

## Run it

Needs a superuser on an empty database. `append_only.sql` creates two roles, `app_owner`
(owns the table, runs the migrations) and `app_runtime` (what the application connects
as), neither a superuser, and runs each step as one of them via `SET ROLE`.

```bash
createdb aud
psql -X -v ON_ERROR_STOP=1 -d aud -f append_only.sql   # schema, the three defences, the attacks
psql -X -v ON_ERROR_STOP=1 -d aud -f measure.sql       # 2,000,000 events: index vs projection
python crypto_erasure.py                               # erasure without deleting the row
```

Or with Docker (`psql` reads the script from stdin):

```bash
docker run -d --name pg18 -e POSTGRES_PASSWORD=pg postgres:18
docker exec pg18 createdb -U postgres aud
docker exec -i pg18 psql -X -U postgres -v ON_ERROR_STOP=1 -d aud < append_only.sql
docker exec -i pg18 psql -X -U postgres -v ON_ERROR_STOP=1 -d aud < measure.sql
```

Every claim in `append_only.sql` is checked by an assertion: if PostgreSQL behaves
differently, the script stops with `ASSERTION FAILED` and exit code 3. The schema and
the roles are left in place for `measure.sql`. Teardown:

```sql
DROP DATABASE aud;
DROP ROLE app_runtime;
DROP ROLE app_owner;
```

## The three defences, and how each one falls

| Defence | Stops `app_runtime` | Stops the owner |
|---|---|---|
| `GRANT INSERT, SELECT` only | Yes: `permission denied for table audit_events` | **No**: the owner is above table privileges |
| `BEFORE UPDATE/DELETE` trigger | Yes | **No**: `ALTER TABLE ... DISABLE TRIGGER` and the `UPDATE`, two statements |
| Hash chain | Yes | **No**: a nine-line function recomputes it |

`session_replication_role = replica` silences every trigger, but the owner cannot set it
(`permission denied to set parameter "session_replication_role"`); a superuser can.

## The hash chain

Each row's hash covers every column (`id`, `tenant_id`, `actor_id`, `action`, `subject`,
`occurred_at` in UTC, `payload`) plus `prev_hash`, encoded as a JSON array so that field
boundaries cannot move. `chain_check` verifies each row against its own fields **and**
that its `prev_hash` is the hash of the previous row by `id` (genesis `\x00` for the
first). The trigger assumes serialized inserts: two concurrent inserts can link to the
same predecessor, and `chain_check` then reports the fork as broken.

Over five fixed events (fixed UUIDs, timestamps and payloads, so the hashes below are
reproducible), each scenario rolled back after checking:

```text
   untampered -> rows: 5 broken: 0 anchor: matches
   row 3 subject changed       -> rows: 5 broken: 1 anchor: matches
   row 3 occurred_at changed   -> rows: 5 broken: 1 anchor: matches
   row 3 payload changed       -> rows: 5 broken: 1 anchor: matches
   row 3 field boundary moved  -> rows: 5 broken: 1 anchor: matches
   row 3 deleted               -> rows: 4 broken: 1 anchor: matches

   row 3 action -> hidden      -> rows: 5 broken: 1
   ... and chain recomputed    -> rows: 5 broken: 0 anchor: DIFFERS
   ...
   row 3 deleted + recomputed  -> rows: 4 broken: 0 anchor: DIFFERS
   row 6 (after the anchor) altered + recomputed -> rows: 6 broken: 0 anchor: matches (NOT detected)
```

The first version of this artifact hashed only `tenant_id`, `actor_id`, `action` and
`subject`, concatenated, and checked each row only against its own `prev_hash`. Against
the same scenarios it reported `broken: 0` for the `occurred_at`, `payload`, field
boundary and deleted-row cases.

## What does work

Publish `SELECT id, head FROM chain_head` somewhere the database team cannot rewrite,
then check with `SELECT * FROM anchor_check(<id>, '<head>')`. It compares the hash stored
today at the anchored id, not the current head (every legitimate insert changes that):

```text
published head: id 5 : 005dd1882902e906e74ec897b10a4c5dabff90bcbf75fe0507fa9bf8863b2670
head now:              c622092651023532400096e6637126792505ea219b9cb49b8bd7646392848c69
```

The anchor does not prevent tampering. It makes tampering detectable, and only for
rows up to the last publication.

## Measurements

`measure.sql` empties the table (the owner disables `no_truncate` to do it) and loads
2,000,000 events with one `INSERT ... SELECT` through the real table: the `do_chain`
trigger hashes and links every row (about 24 s here), and `chain_check` then reports
2,000,000 rows, 0 broken. Generator: `setseed(0.2026)`, 10 tenants, 200 actors and
50,000 subjects, each drawn independently (an average subject appears in 9.82 of the 10
tenants; 490,885 tenant x subject pairs). The pair queried comes from an existing row
(5 events). Each query runs 5 times under `EXPLAIN (ANALYZE, BUFFERS)`.

PostgreSQL 18.4, `shared_buffers` 128 MB, `max_parallel_workers_per_gather` 2; two
sessions of 5 runs each:

| | Time | Size |
|---|---|---|
| `SELECT 1` (baseline) | 0.001-0.004 ms | — |
| Query without index (parallel seq scan, 52,632 buffers) | 39.6-45.4 ms | table 411 MB (567 MB with indexes) |
| Query with `(tenant_id, subject, occurred_at DESC)` | 0.048-0.058 ms first run, 0.005-0.020 ms after | index 113 MB (27.4% of the table) |
| Query against the projection | 0.036-0.037 ms first run, 0.004-0.008 ms after | 63 MB with its primary key (56% of the index), 490,885 rows |

Verified on PostgreSQL 18.4, cryptography 48.0.0, Python 3.12.10.

## CI

`ci.sh` runs the three files on a throwaway database at `$PGHOST` and fails unless every
assertion passes and the printed figures match: each attack's result, every tamper scenario,
both chain heads, and for 2,000,000 events 490,885 pairs, 52,632 buffers per sequential scan,
411 / 113 / 43 / 567 MB, 27.4%, a 63 MB projection; timings only as a sanity check.
