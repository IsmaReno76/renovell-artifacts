#!/usr/bin/env bash
# CI for blind-indexes: runs measure.py and schema.sql and fails if any figure in the
# article does not reproduce.
#
# Needs: python3 with `cryptography` (see README), and psql reaching PostgreSQL 18 through
# the standard libpq variables (PGHOST, PGPORT, PGUSER, PGPASSWORD).
#
# Exact checks for everything deterministic (schema.sql derives all data from the row
# number, so plans, buffers, sizes and sample rows are fixed). measure.py draws random keys
# on every run, so its truncation table is checked against loose statistical bounds, wide
# enough never to flake, narrow enough to catch a different shape.
set -euo pipefail
cd "$(dirname "$0")"

export PGUSER="${PGUSER:-postgres}"
export PYTHONIOENCODING=utf-8
DB="ci_bidx_$$"
PY_OUT="$(mktemp)"
SQL_OUT="$(mktemp)"

cleanup() {
  psql -X -q -d postgres -c "DROP DATABASE IF EXISTS $DB" >/dev/null 2>&1 || true
  rm -f "$PY_OUT" "$SQL_OUT"
}
trap cleanup EXIT

FAILED=0
fail() { echo "CI FAILED: $*" >&2; FAILED=1; }
# The output must contain this exact line.
expect_line() { grep -qxF -- "$2" "$1" || fail "missing line in output: $2"; }

# ── measure.py ───────────────────────────────────────────────────────────────
python3 measure.py | tee "$PY_OUT"

# AAD binds the ciphertext to its place.
expect_line "$PY_OUT" '  correct AAD  -> ana@example.com'
expect_line "$PY_OUT" "  another tenant's AAD -> InvalidTag: does not decrypt"
# The HMAC normalises nothing.
expect_line "$PY_OUT" '  same text -> same index:       True'
expect_line "$PY_OUT" '  different text -> different index: True'
expect_line "$PY_OUT" '  case-insensitive by itself?    False'

# Truncation table over 200,000 distinct values. Article ranges (five runs):
#   16 bits: 62,398-62,482 distinct, 4.05 rows/lookup · 24: 1,160-1,252 collisions, 1.01
#   32: 4-7 collisions, 1.00 · 48 and above: 200,000 distinct, 0 collisions, 1.00
# Random keys on every run: the bounds below are about +-6 sigma around the expected value.
awk '
  $1 ~ /^(16|24|32|48|64|128)$/ && NF == 4 {
    bits = $1; d = $2; c = $3; r = $4; gsub(",", "", d); gsub(",", "", c)
    seen[bits] = 1
    if (d + c != 200000) { print "bits " bits ": distinct + collisions != 200,000"; bad = 1 }
    if (bits == 16 && (d < 62100 || d > 62800 || r < 4.00 || r > 4.10)) { print "16 bits: " $0; bad = 1 }
    if (bits == 24 && (c < 1000 || c > 1400 || r != "1.01"))             { print "24 bits: " $0; bad = 1 }
    if (bits == 32 && (c > 25 || r != "1.00"))                            { print "32 bits: " $0; bad = 1 }
    if (bits + 0 >= 48 && (d != 200000 || c != 0 || r != "1.00"))         { print bits " bits: " $0; bad = 1 }
  }
  END {
    n = 0; for (b in seen) n++
    if (n != 6) { print "truncation table: expected 6 rows, got " n; bad = 1 }
    exit bad
  }' "$PY_OUT" || fail "truncation table out of bounds (see above)"

# Low cardinality leaks the whole distribution: exact.
expect_line "$PY_OUT" '  rows: 10,000 · distinct values in the column: 5'
grep -qF '  distinct blind indexes: 5  <-' "$PY_OUT" || fail 'distinct blind indexes != 5'
for g in '1:  6000 rows (60.0%)' '2:  2500 rows (25.0%)' '3:  1000 rows (10.0%)' \
         '4:   400 rows ( 4.0%)' '5:   100 rows ( 1.0%)'; do
  grep -qF "    group $g" "$PY_OUT" || fail "low-cardinality group missing: group $g"
done

# Rotating the blind-index key: zero rows, no error; IN over live versions finds it.
expect_line "$PY_OUT" '  row 0 key_version: 1 · still decrypts: u0@x.com'
expect_line "$PY_OUT" '  looking up u3@x.com with the v2 index -> 0 rows'
expect_line "$PY_OUT" '  looking up across live versions [1, 2] -> 1 row(s)'

# ── schema.sql ───────────────────────────────────────────────────────────────
psql -X -q -d postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE $DB"
# Unaligned output (-A) so values can be matched as whole lines; the values are the same.
psql -X -A -v ON_ERROR_STOP=1 -d "$DB" -f schema.sql 2>&1 | tee "$SQL_OUT"

# Realistic emails: 28.3 chars on average; ciphertext + nonce 56.3 bytes per row.
grep -qE '^28\.3[|][0-9]+[|][0-9]+[|]56\.3$' "$SQL_OUT" || fail 'avg email 28.3 chars / 56.3 stored bytes'

# Each EXPLAIN in order: index used, Index Searches and the node's Buffers line (the
# "Planning:" buffers come after it and are ignored).
PLANS="$(awk '
  /^Index Scan using / { node = $4; want = 1; next }
  want && /Index Searches:/ { s = $3 }
  want && /^  Buffers: shared/ {
    h = 0; r = 0
    if (match($0, /hit=[0-9]+/))  h = substr($0, RSTART + 4, RLENGTH - 4)
    if (match($0, /read=[0-9]+/)) r = substr($0, RSTART + 5, RLENGTH - 5)
    print node, s, h, r, h + r; want = 0
  }' "$SQL_OUT")"
echo "$PLANS" | awk '{ printf "plan %d: %s searches=%s hit=%s read=%s total=%s\n", NR, $1, $2, $3, $4, $5 }'
# Equality: Index Scan, 1 search, "shared hit=1 read=3" for both the blind index and plaintext.
[ "$(echo "$PLANS" | sed -n '1,2p' | tr '\n' ';')" = 'uq_bidx 1 1 3 4;idx_plain 1 1 3 4;' ] \
  || fail 'equality plans: expected uq_bidx and idx_plain, 1 search, shared hit=1 read=3'
# IN (...) over 1/2/3/5 live versions: searches 1/2/3/5, buffers 4/7/10/16.
[ "$(echo "$PLANS" | sed -n '3,6p' | awk '{ print $1, $2, $5 }' | tr '\n' ';')" \
  = 'uq_bidx 1 4;uq_bidx 2 7;uq_bidx 3 10;uq_bidx 5 16;' ] \
  || fail 'IN (...) plans: expected searches 1/2/3/5 and buffers 4/7/10/16 on uq_bidx'

# Uniqueness through the blind index.
grep -qE '^(psql:[^ ]*: )?ERROR: +duplicate key value violates unique constraint "uq_bidx"' "$SQL_OUT" \
  || fail 'duplicate-key error on uq_bidx'

# ORDER BY the blind index: plausible and meaningless.
expect_line "$SQL_OUT" 'carmen.gil146728@hotmail.com|alberto.alonso100195@gmail.com'
expect_line "$SQL_OUT" 'marta.sanchez234472@hotmail.com|alberto.alonso100595@hotmail.com'
expect_line "$SQL_OUT" 'laura.navarro141830@empresa.com|alberto.alonso100995@outlook.es'

# Disk: table 90 MB, blind index 17 MB, plaintext index 20 MB.
grep -qE '^90 MB[|][0-9]+ MB[|]17 MB[|]20 MB$' "$SQL_OUT" \
  || fail 'sizes: expected 90 MB total, 17 MB blind index, 20 MB text index'

if [ "$FAILED" -ne 0 ]; then
  echo "ci.sh: at least one figure did not reproduce" >&2
  exit 1
fi
echo
echo "ci.sh: every figure reproduced"
