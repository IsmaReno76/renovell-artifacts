#!/usr/bin/env bash
# CI for tenant-isolation-sweep: re-runs the artifact on the FastAPI versions the article
# names and fails if any figure it reports does not reproduce.
#
#   - FastAPI 0.136.0: the naive sweep (iterate app.routes, keep APIRoute) sees 9 routes.
#   - FastAPI 0.137.0: the same sweep sees 0 routes and is green even on the vulnerable API.
#   - On both, and on the latest release: the four tests pass on app/main.py, and
#     check_flattening.py exits 0 (tests/routes.py sees the 9 routes, depends_on finds the
#     tenant context in 6 of 6 declaration sites).
#   - Vulnerable API: the static sweep flags 2 routes, the cross-tenant probe 3 leaks.
#
# No database: needs only Python 3.12 and network access to PyPI. Each FastAPI version is
# installed in its own throwaway virtualenv.
set -euo pipefail
cd "$(dirname "$0")"
HERE="$(pwd)"

PY="${PYTHON:-python3}"
command -v "$PY" >/dev/null 2>&1 || PY=python
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail() { echo "CI FAILED: $*" >&2; exit 1; }
expect() { grep -qF -- "$2" "$1" || fail "missing in $(basename "$1"): $2"; }

# Creates a venv with the given FastAPI and prints the path of its python.
venv_with() {
  local version="$1" dir="$WORK/venv-$1"
  "$PY" -m venv "$dir"
  local vpy="$dir/bin/python"
  [ -x "$vpy" ] || vpy="$dir/Scripts/python.exe"   # Windows (Git Bash)
  if [ "$version" = latest ]; then
    "$vpy" -m pip install -q --disable-pip-version-check fastapi httpx pytest
  else
    "$vpy" -m pip install -q --disable-pip-version-check "fastapi==$version" httpx pytest
  fi
  echo "$vpy"
}

run_version() {
  local version="$1" naive="$2"
  echo "=== FastAPI $version"
  local vpy; vpy="$(venv_with "$version")"
  local log="$WORK/flattening-$version.log"

  # The four assertions, green on the fixed API.
  "$vpy" -m pytest -q -p no:cacheprovider || fail "FastAPI $version: tests fail on app/main.py"

  # The claims about the sweep itself.
  "$vpy" check_flattening.py | tee "$log" || fail "FastAPI $version: check_flattening.py failed"
  expect "$log" "naive sweep sees $naive"
  expect "$log" "tests/routes.py sees 9"
  expect "$log" "depends_on finds the context in 6 of 6 declaration sites; control (declared nowhere) detected: False"
  if [ "$naive" = 0 ]; then
    # 0.137: the naive sweep is green even on the vulnerable API.
    grep -E '^ +vulnerable .*naive sweep sees 0 -> green \(0 offenders\)' "$log" >/dev/null \
      || fail "FastAPI $version: naive sweep not green-on-nothing for the vulnerable API"
  else
    # 0.136: it sees the 9 routes and flags the 2 offenders.
    grep -E '^ +vulnerable .*naive sweep sees 9 -> red \(2 offenders\)' "$log" >/dev/null \
      || fail "FastAPI $version: naive sweep did not flag 2 offenders on the vulnerable API"
  fi
  LAST_VPY="$vpy"
}

run_version 0.136.0 9     # "en 0.136 encuentra las 9 rutas del ejemplo"
run_version 0.137.0 0     # "en 0.137, cero"
run_version latest  0     # still wrapped on the current release; the robust sweep still sees 9

# The vulnerable API: swap it in for main.py in a copy and watch the sweep work.
echo "=== Vulnerable API (FastAPI latest)"
cp -r "$HERE" "$WORK/vuln"
cp "$WORK/vuln/app/main_vulnerable_example.py" "$WORK/vuln/app/main.py"
VLOG="$WORK/vulnerable.log"
( cd "$WORK/vuln" && "$LAST_VPY" -m pytest -q -p no:cacheprovider ) > "$VLOG" 2>&1 \
  && { cat "$VLOG"; fail "the vulnerable API passed every test"; }
cat "$VLOG"
expect "$VLOG" "2 failed, 2 passed"
expect "$VLOG" "routes with no tenant context:"
expect "$VLOG" "DELETE /equipment/{equipment_id}"
expect "$VLOG" "GET    /equipment/{equipment_id}"
expect "$VLOG" "cross-tenant leaks:"
expect "$VLOG" "GET /equipment/{id} returns 200 for another tenant's resource"
expect "$VLOG" "DELETE /equipment/{id} deletes another tenant's resource (200)"
expect "$VLOG" "GET /inspections/ includes 1 row(s) from another tenant"

echo
echo "ci.sh: every figure reproduced"
