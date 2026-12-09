"""Checks the claims the article makes about the sweep itself, on the installed FastAPI.

    python check_flattening.py

1. What `app.routes` contains, and how many routes a naive sweep (iterate
   `app.routes`, keep `APIRoute`) sees, against how many `tests/routes.py` sees.
2. The naive sweep's verdict on both sample APIs: on the version where it sees
   zero routes it is green even on the vulnerable one.
3. That `depends_on` finds the tenant context in all six places it can be
   declared, and does not find it when it is declared nowhere.

Run it once per FastAPI version. Exits with code 3 if any check fails.
"""
import sys
from typing import Annotated

import fastapi
from fastapi import APIRouter, Depends, FastAPI
from fastapi.routing import APIRoute

from app import main, main_vulnerable_example
from app.tenancy import Tenant, require_tenant
from tests.routes import depends_on, endpoints
from tests.test_tenant_isolation import PUBLIC

failures: list[str] = []


def check(ok: bool, what: str) -> None:
    if not ok:
        failures.append(what)


def naive_offenders(app: FastAPI) -> tuple[int, list[str]]:
    routes = [r for r in app.routes if isinstance(r, APIRoute)]
    offenders = [
        f"{m} {r.path}"
        for r in routes
        for m in sorted(r.methods)
        if (m, r.path) not in PUBLIC and not depends_on(r.dependant, require_tenant)
    ]
    return len(routes), offenders


print(f"FastAPI {fastapi.__version__} | Python {sys.version.split()[0]}")

# 1 and 2 --------------------------------------------------------------------
for label, module in [("fixed", main), ("vulnerable", main_vulnerable_example)]:
    app = module.create_app()
    types = sorted({type(r).__name__ for r in app.routes})
    seen, offenders = naive_offenders(app)
    flattened = len(endpoints(app))
    verdict = "red" if offenders else "green"
    print(
        f"  {label:10} app.routes types: {', '.join(types):26} "
        f"naive sweep sees {seen} -> {verdict} ({len(offenders)} offenders) | "
        f"tests/routes.py sees {flattened}"
    )
    check(flattened == 9, f"{label}: flattening found {flattened} routes, expected 9")
    wrapped = "_IncludedRouter" in types
    check(seen == (0 if wrapped else 9), f"{label}: naive sweep saw {seen} routes")


# 3 --------------------------------------------------------------------------
async def current_user(ctx: Tenant):
    return ctx


def build(site: str) -> FastAPI:
    dep = [Depends(require_tenant)]
    app = FastAPI(dependencies=dep) if site == "FastAPI(dependencies=...)" else FastAPI()
    router = APIRouter(dependencies=dep if site == "APIRouter(dependencies=...)" else [])
    if site == "endpoint signature":
        @router.get("/x")
        async def x(ctx: Tenant):
            return {}
    elif site == "nested dependency":
        @router.get("/x")
        async def x(user: Annotated[object, Depends(current_user)]):
            return {}
    else:
        @router.get("/x", dependencies=dep if site == "route decorator" else None)
        async def x():
            return {}
    app.include_router(router, dependencies=dep if site == "include_router(dependencies=...)" else None)
    return app


SITES = [
    "endpoint signature",
    "nested dependency",
    "APIRouter(dependencies=...)",
    "include_router(dependencies=...)",
    "route decorator",
    "FastAPI(dependencies=...)",
]


def detected(site: str) -> bool:
    eps = [e for e in endpoints(build(site)) if e.path == "/x"]
    return len(eps) == 1 and depends_on(eps[0].dependant, require_tenant)


found = sum(detected(site) for site in SITES)
control = detected("nowhere (control)")
print(f"  depends_on finds the context in {found} of {len(SITES)} declaration sites; "
      f"control (declared nowhere) detected: {control}")
check(found == len(SITES), f"depends_on found the context in only {found} of {len(SITES)} sites")
check(not control, "depends_on found a context that was never declared")

if failures:
    print("FAILED:\n  " + "\n  ".join(failures))
    sys.exit(3)
print("OK")
