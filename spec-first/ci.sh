#!/usr/bin/env bash
# CI for spec-first: runs check_specs.py and the tests, and checks that the checker breaks
# the build in both directions the article describes. No database.
#
# Needs: python3, and pytest for the test run (check_specs.py itself has no dependencies).
# The two failure cases run on a temporary copy; the artifact is never modified.
set -euo pipefail
cd "$(dirname "$0")"

export PYTHONIOENCODING=utf-8
export PYTHONDONTWRITEBYTECODE=1
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

FAILED=0
fail() { echo "CI FAILED: $*" >&2; FAILED=1; }
expect_line() { grep -qxF -- "$2" "$1" || fail "missing line in output: $2"; }

# Runs check_specs.py from directory $1, output to $2; prints and returns its exit code.
run_check() {
  local rc=0
  python3 "$1/check_specs.py" > "$2" 2>&1 || rc=$?
  cat "$2"; echo "exit code: $rc"
  return "$rc"
}

# ── 1. As shipped: four requirements, four covered, exit 0 ──────────────────
rc=0; run_check . "$TMP/as-shipped.txt" || rc=$?
[ "$rc" -eq 0 ] || fail "check_specs.py as shipped: exit $rc, expected 0"
expect_line "$TMP/as-shipped.txt" '4 requirements · 4 covered'
expect_line "$TMP/as-shipped.txt" '  [ok  ] TI-1 — No route reaches tenant data without tenant context'
expect_line "$TMP/as-shipped.txt" "  [ok  ] TI-2 — No route returns, deletes or modifies another tenant's rows"
expect_line "$TMP/as-shipped.txt" '  [ok  ] TI-3 — The route enumeration itself is verified'
expect_line "$TMP/as-shipped.txt" '  [ok  ] TI-4 — RLS fails closed on a pooled connection'

# The tests themselves pass (the article's loop runs `pytest -q` after check_specs.py).
python3 -m pytest -q -p no:cacheprovider tests | tee "$TMP/pytest.txt"
grep -qE '^4 passed' "$TMP/pytest.txt" || fail 'pytest: expected 4 passed'

# ── 2. Remove the TI-4 test: "4 requirements · 3 covered", exit 1 ───────────
mkdir -p "$TMP/no-ti4" && cp -r check_specs.py specs tests "$TMP/no-ti4/"
# TI-4's test is the last function in the file: drop it from its def to the end.
sed -i.bak '/^def test_rls_fails_closed_on_a_pooled_connection/,$d' "$TMP/no-ti4/tests/test_isolation.py"
rm -f "$TMP/no-ti4/tests/test_isolation.py.bak"
! grep -q 'TI-4' "$TMP/no-ti4/tests/test_isolation.py" || fail 'could not remove the TI-4 test from the copy'
rc=0; run_check "$TMP/no-ti4" "$TMP/no-ti4.txt" || rc=$?
[ "$rc" -eq 1 ] || fail "without the TI-4 test: exit $rc, expected 1"
expect_line "$TMP/no-ti4.txt" '4 requirements · 3 covered'
expect_line "$TMP/no-ti4.txt" '  [MISS] TI-4 — RLS fails closed on a pooled connection'
expect_line "$TMP/no-ti4.txt" 'requirements with no test:'
expect_line "$TMP/no-ti4.txt" '  TI-4 — RLS fails closed on a pooled connection'

# ── 3. A test covering a TI-9 that does not exist: orphan reported, exit 1 ──
mkdir -p "$TMP/orphan" && cp -r check_specs.py specs tests "$TMP/orphan/"
printf '\n\ndef test_orphan():\n    """Covers: TI-9"""\n    assert True\n' >> "$TMP/orphan/tests/test_isolation.py"
rc=0; run_check "$TMP/orphan" "$TMP/orphan.txt" || rc=$?
[ "$rc" -eq 1 ] || fail "with a test covering TI-9: exit $rc, expected 1"
expect_line "$TMP/orphan.txt" 'tests covering requirements that no longer exist:'
expect_line "$TMP/orphan.txt" '  TI-9 (referenced by test_isolation.py)'

if [ "$FAILED" -ne 0 ]; then
  echo "ci.sh: at least one expected output did not reproduce" >&2
  exit 1
fi
echo
echo "ci.sh: every expected output reproduced"
