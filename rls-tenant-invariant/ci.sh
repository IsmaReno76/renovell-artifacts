#!/usr/bin/env bash
# CI for rls-tenant-invariant: runs rls_tenant_invariant.sql on a fresh database and fails
# if any figure in the article does not reproduce.
#
# Connection: the standard libpq variables (PGHOST, PGPORT, PGUSER, PGPASSWORD). The user
# must be a superuser: the script creates and drops two roles.
#
# The SQL script asserts every claim itself and exits 3 on the first one that fails; this
# wrapper propagates that exit code and also checks the printed values the article quotes.
set -euo pipefail
cd "$(dirname "$0")"

export PGUSER="${PGUSER:-postgres}"
DB="ci_rti_$$"
LOG="$(mktemp)"

cleanup() {
  psql -X -q -d postgres -c "DROP DATABASE IF EXISTS $DB" >/dev/null 2>&1 || true
  # Only left behind if the script stopped half-way.
  psql -X -q -d postgres -c "DROP ROLE IF EXISTS rti_owner" >/dev/null 2>&1 || true
  psql -X -q -d postgres -c "DROP ROLE IF EXISTS rti_app" >/dev/null 2>&1 || true
  rm -f "$LOG"
}
trap cleanup EXIT

fail() { echo "CI FAILED: $*" >&2; exit 1; }

# Expect a line containing exactly this text (fixed string).
expect_line() { grep -qF -- "$1" "$LOG" || fail "missing in output: $1"; }

psql -X -q -d postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE $DB"

# The script's own assertions: exit code 3 on failure, propagated by set -e + pipefail.
psql -X -v ON_ERROR_STOP=1 -d "$DB" -f rls_tenant_invariant.sql 2>&1 | tee "$LOG"

# The values the article quotes, as the script prints them.
expect_line 'enabled = t , forced = f'                                     # ENABLE without FORCE
expect_line 'owner, tenant 1 set, no FORCE: sees 3 of 3 rows'              # "3 de 3"
expect_line 'owner, tenant 1 set, with FORCE: sees 2 of 3 rows'
expect_line 'fresh connection: setting is NULL = t'                        # NULL on a new connection
expect_line 'fresh connection, no tenant: 0 rows'
expect_line 'after COMMIT, same connection: NULL = f , empty string = t'   # '' after COMMIT, not NULL
expect_line 'next request, which set no tenant, sees 1 row of tenant 2'    # plain SET leaks
# The error itself, not the "(expected above: ...)" echo that quotes it.
grep -qE '^(psql:[^ ]*: )?ERROR: +invalid input syntax for type uuid: ""' "$LOG" \
  || fail 'section 4: no "invalid input syntax for type uuid" error without nullif'
expect_line 'with nullif, same reused connection: 0 rows and no error'     # "0 filas, y no un error"
expect_line 'provolatile = s'                                              # current_setting is STABLE
expect_line 'All assertions passed on PostgreSQL 18.'

echo
echo "ci.sh: every figure reproduced"
