#!/usr/bin/env bash
# CI for append-only-audit: runs append_only.sql, measure.sql and crypto_erasure.py and
# fails if any figure in the article does not reproduce.
#
# Needs: python3 with `cryptography` (see README), and psql reaching PostgreSQL 18 through
# the standard libpq variables (PGHOST, PGPORT, PGUSER, PGPASSWORD). The user must be a
# superuser: append_only.sql creates two roles and checks session_replication_role.
#
# append_only.sql asserts every claim itself (exit 3 on failure); this wrapper propagates
# that and also checks the exact values the article prints. measure.sql loads 2,000,000
# events with a fixed seed, so counts, buffers and sizes are exact; timings are only
# sanity-checked (the article gives ranges).
set -euo pipefail
cd "$(dirname "$0")"

export PGUSER="${PGUSER:-postgres}"
export PYTHONIOENCODING=utf-8
DB="ci_aud_$$"
OUT1="$(mktemp)"; OUT2="$(mktemp)"; OUT3="$(mktemp)"

cleanup() {
  psql -X -q -d postgres -c "DROP DATABASE IF EXISTS $DB" >/dev/null 2>&1 || true
  psql -X -q -d postgres -c "DROP ROLE IF EXISTS app_runtime" >/dev/null 2>&1 || true
  psql -X -q -d postgres -c "DROP ROLE IF EXISTS app_owner" >/dev/null 2>&1 || true
  rm -f "$OUT1" "$OUT2" "$OUT3"
}
trap cleanup EXIT

FAILED=0
fail() { echo "CI FAILED: $*" >&2; FAILED=1; }
expect_line() { grep -qxF -- "$2" "$1" || fail "missing line in output: $2"; }

psql -X -q -d postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE $DB"

# ── append_only.sql: the three defences and the attacks on the chain ────────
psql -X -A -v ON_ERROR_STOP=1 -d "$DB" -f append_only.sql 2>&1 | tee "$OUT1"

# Attack 1: grants stop app_runtime, not the owner.
expect_line "$OUT1" '   INSERT   -> INSERT 5'
expect_line "$OUT1" '   UPDATE   -> ERROR: permission denied for table audit_events'
expect_line "$OUT1" '   DELETE   -> ERROR: permission denied for table audit_events'
expect_line "$OUT1" '   TRUNCATE -> ERROR: permission denied for table audit_events'
expect_line "$OUT1" '   UPDATE   -> UPDATE 1'
expect_line "$OUT1" '   value now: rewritten'
# Attack 2: the trigger stops the owner until the owner disables it.
expect_line "$OUT1" '   UPDATE   -> ERROR: audit_events is append-only'
expect_line "$OUT1" '   TRUNCATE -> ERROR: audit_events is append-only'
expect_line "$OUT1" '   value now: bypassed'
expect_line "$OUT1" '   ERROR: permission denied to set parameter "session_replication_role"'
# Attack 3: the chain catches every tamper that is not recomputed...
expect_line "$OUT1" '   untampered -> rows: 5 broken: 0 anchor: matches'
expect_line "$OUT1" '   row 3 subject changed       -> rows: 5 broken: 1 anchor: matches'
expect_line "$OUT1" '   row 3 occurred_at changed   -> rows: 5 broken: 1 anchor: matches'
expect_line "$OUT1" '   row 3 payload changed       -> rows: 5 broken: 1 anchor: matches'
expect_line "$OUT1" '   row 3 field boundary moved  -> rows: 5 broken: 1 anchor: matches'
expect_line "$OUT1" '   row 3 deleted               -> rows: 4 broken: 1 anchor: matches'
# ...and none that is: only the external anchor does.
expect_line "$OUT1" '   row 3 action -> hidden      -> rows: 5 broken: 1'
expect_line "$OUT1" '   ... and chain recomputed    -> rows: 5 broken: 0 anchor: DIFFERS'
for row in '1|read|patient:1' '2|read|patient:2' '3|hidden|patient:3' '4|export|patient:2' '5|read|patient:4'; do
  expect_line "$OUT1" "$row"
done
# Fixed data, so the published head and the recomputed head are reproducible hashes.
expect_line "$OUT1" '   published head: id 5 : 005dd1882902e906e74ec897b10a4c5dabff90bcbf75fe0507fa9bf8863b2670'
expect_line "$OUT1" '   head now:       c622092651023532400096e6637126792505ea219b9cb49b8bd7646392848c69'
expect_line "$OUT1" '   row 3 deleted + recomputed  -> rows: 4 broken: 0 anchor: DIFFERS'
expect_line "$OUT1" '   row 6 (after the anchor) altered + recomputed -> rows: 6 broken: 0 anchor: matches (NOT detected)'
grep -qF 'All assertions passed on PostgreSQL 18.' "$OUT1" || fail 'append_only.sql did not finish'

# ── measure.sql: 2,000,000 events, no index vs index vs projection ──────────
psql -X -A -v ON_ERROR_STOP=1 -d "$DB" -f measure.sql 2>&1 | tee "$OUT2"

expect_line "$OUT2" '2000000|10|200|50000|490885'      # events, tenants, actors, subjects, pairs
expect_line "$OUT2" '9.82'                             # avg tenants per subject (README)
expect_line "$OUT2" '2000000|0'                        # chain_check after the load: 0 broken
grep -qE '^Queried pair: .* -> 5 events$' "$OUT2" || fail 'queried pair: expected 5 events'

# Per-run rows "run|node|exec_ms|buf_hit|buf_read", grouped by the section echoed above them.
RUNS="$(awk -F'|' '
  /^Baseline/              { sec = "base" }
  /^Without index/         { sec = "seq" }
  /^With index/            { sec = "idx" }
  /^Against the projection/{ sec = "proj" }
  /^Sizes/                 { sec = "" }
  sec != "" && NF == 5 && $1 ~ /^[0-9]+$/ { print sec, ($2 == "Index Scan" ? "IndexScan" : $2), $3, $4 + $5 }
' "$OUT2")"
echo "$RUNS"
echo "$RUNS" | awk '
  { n[$1]++ }
  $1 == "seq"  { if ($4 != 52632) { print "seq scan buffers " $4 " != 52632"; bad = 1 }
                 if (min_seq == "" || $3 < min_seq) min_seq = $3 }
  $1 == "idx"  { if ($2 != "IndexScan") { print "with index: node " $2; bad = 1 }
                 if ($3 > max_idx) max_idx = $3 }
  $1 == "proj" { if ($2 != "IndexScan") { print "projection: node " $2; bad = 1 } }
  END {
    if (n["base"] != 5 || n["seq"] != 5 || n["idx"] != 5 || n["proj"] != 5) { print "expected 5 runs per query"; bad = 1 }
    # Timings: sanity only. The article reports 40-45 ms vs 0.005-0.058 ms (~700-9,000x).
    if (!(min_seq > 10 * max_idx)) { print "seq scan not clearly slower than the index: " min_seq " vs " max_idx; bad = 1 }
    if (max_idx > 50) { print "index query slower than 50 ms: " max_idx; bad = 1 }
    exit bad
  }' || fail 'query runs (see above): expected 52,632 buffers without index, Index Scan with index and on the projection'

expect_line "$OUT2" 'Index Scan using idx_subject on audit_events (actual rows=5.00 loops=1)'
expect_line "$OUT2" '  Index Searches: 1'

# Sizes: table 411 MB (567 MB with indexes), pkey 43 MB, index 113 MB = 27.4% of the table.
expect_line "$OUT2" '567 MB|411 MB|43 MB|113 MB|27.4'
# Projection: 490,885 rows, 63 MB with its primary key, a little over half the index (56%).
grep -qE '^490885[|]63 MB[|][0-9]+ MB[|][0-9]+ MB[|]56\.[0-9]$' "$OUT2" \
  || fail 'projection: expected 490885 rows, 63 MB, 56% of the index'

# ── crypto_erasure.py: erasure without deleting the row ─────────────────────
python3 crypto_erasure.py | tee "$OUT3"
expect_line "$OUT3" '   patient:1 -> diagnosis viewed by dr. X'
expect_line "$OUT3" '   patient:2 -> record exported'
expect_line "$OUT3" '   patient:1 -> key destroyed: the event exists, its content does not'
[ "$(grep -cxF '   patient:2 -> record exported' "$OUT3")" -eq 2 ] || fail 'patient:2 must stay readable after the erasure'
expect_line "$OUT3" 'rows still in the log: 2'
expect_line "$OUT3" 'hash chain recomputed from the rows: head identical before and after erasure'

if [ "$FAILED" -ne 0 ]; then
  echo "ci.sh: at least one figure did not reproduce" >&2
  exit 1
fi
echo
echo "ci.sh: every figure reproduced"
