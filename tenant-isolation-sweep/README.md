# Multi-tenant isolation sweep · FastAPI

Companion artifact for the article [*Auditing Tenant Isolation Across an API You Didn't Design*](https://renovell.com/en/blog/auditing-tenant-isolation-in-production) (in Spanish: [*Cómo auditar el aislamiento de una API que ya está en producción*](https://renovell.com/es/blog/auditar-aislamiento-api-produccion)).

Four assertions that turn cross-tenant isolation into a CI gate:

1. `test_the_sweep_actually_sees_routes` — the guard for the guard. Without it, everything
   below can pass green having audited nothing.
2. `test_every_route_requires_tenant_context` — static sweep of the dependency tree.
   Deny by default.
3. `test_the_allowlist_has_no_dead_entries` — stops exemptions from outliving the routes
   they were written for.
4. `test_no_route_returns_another_tenants_data` — cross-tenant probe. Catches the defect
   the static sweep structurally cannot see.

## Run it

```bash
pip install fastapi httpx pytest
pytest -q                      # the four assertions
python check_flattening.py     # the claims about the sweep itself, on the installed FastAPI
```

`pytest.ini` puts the artifact root on `sys.path`, so `pytest -q` works from this folder.

`bash ci.sh` is what CI runs: it installs FastAPI 0.136.0, 0.137.0 and the latest release
in throwaway virtualenvs, runs both of the above on each, swaps in the vulnerable API, and
fails if any figure in the article does not reproduce. No database needed.

`app/main.py` ships with the routes already fixed: all four tests pass.
`app/main_vulnerable_example.py` is the same API with three defects planted — two of
defect A (no tenant context) and one of defect B (asks for the context, ignores it).
Swap it in for `main.py` to watch the sweep work (the messages of the two failing
assertions, as `pytest` prints them):

```text
E           AssertionError: routes with no tenant context:
E         DELETE /equipment/{equipment_id}
E         GET    /equipment/{equipment_id}

E           AssertionError: cross-tenant leaks:
E         GET /equipment/{id} returns 200 for another tenant's resource
E         DELETE /equipment/{id} deletes another tenant's resource (200)
E         GET /inspections/ includes 1 row(s) from another tenant
```

The static sweep finds 2 of 3. The probe finds 3 of 3. That asymmetry is the point.

## Version note

From FastAPI **0.137** onward, `app.routes` returns `_IncludedRouter` wrappers for
everything mounted via `include_router`. Iterating it and filtering on `APIRoute` finds
zero routes, so a sweep written the obvious way passes green without auditing anything.
`tests/routes.py` tolerates both shapes.

| FastAPI | Routes the naive sweep sees |
|---|---|
| 0.136.0 | 9 |
| 0.137.0 | 0 |

`python check_flattening.py` produces that row for whatever FastAPI is installed: the
types in `app.routes`, how many routes the naive sweep sees (and its verdict on the fixed
and the vulnerable API), how many `tests/routes.py` sees, and whether `depends_on` finds
the tenant context in each of the six places it can be declared. Exit code 3 if any
check fails.

All four tests pass, and `check_flattening.py` exits 0, on 0.115.12, 0.136.0, 0.136.1,
0.136.3, 0.137.0, 0.141.1, 0.142.2 and 0.162.0. Python 3.12.10. On 0.137.0 the naive sweep
sees 0 routes and passes green even on the vulnerable API; on 0.136.0 it sees 9 and flags
the 2 offenders.

`effective_route_contexts` and `_IncludedRouter` are FastAPI internals with no stability
guarantee. That is exactly why assertion 1 is not optional: it turns a silent library
change into a red build rather than an empty audit.
