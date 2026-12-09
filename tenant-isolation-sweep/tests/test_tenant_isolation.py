"""Tenant isolation sweep. It fails the build; it does not file a report."""
import pytest
from fastapi.testclient import TestClient

from app.main import create_app
from app.store import TENANT_A, TENANT_B, seed
from app.tenancy import require_tenant
from tests.routes import depends_on, endpoints

# EXPLICIT allowlist. Every entry needs a written reason.
# Anything not listed here must require tenant context.
PUBLIC: dict[tuple[str, str], str] = {
    ("GET", "/health"): "liveness probe, reads no data",
    ("POST", "/auth/login"): "issues the token; runs before a tenant exists",
}


@pytest.fixture(scope="module")
def app():
    return create_app()


def test_the_sweep_actually_sees_routes(app):
    """Guard for the guard: if flattening breaks, nothing below is worth anything."""
    found = endpoints(app)
    assert len(found) >= 9, f"only {len(found)} routes found: the flattening is broken"


def test_every_route_requires_tenant_context(app):
    offenders = [
        str(e)
        for e in endpoints(app)
        if (e.method, e.path) not in PUBLIC and not depends_on(e.dependant, require_tenant)
    ]
    assert not offenders, "routes with no tenant context:\n" + "\n".join(offenders)


def test_the_allowlist_has_no_dead_entries(app):
    real = {(e.method, e.path) for e in endpoints(app)}
    orphans = [f"{m} {p}" for (m, p) in PUBLIC if (m, p) not in real]
    assert not orphans, "allowlist entries that no longer exist:\n" + "\n".join(orphans)


def test_no_route_returns_another_tenants_data(app):
    """Cross-tenant probe: catches what the static sweep cannot see."""
    ids = seed()
    # raise_server_exceptions=False so a 500 does not abort the remaining checks.
    client = TestClient(app, raise_server_exceptions=False)
    a = {"X-Tenant-Id": str(TENANT_A)}

    leaks = []

    # 1. B's resource requested as A
    r = client.get(f"/equipment/{ids['equipment_b']}", headers=a)
    if r.status_code == 200:
        leaks.append("GET /equipment/{id} returns 200 for another tenant's resource")

    # 2. Deleting B's resource as A. Writes matter more: an unfiltered delete does
    #    not leak data, it destroys someone else's.
    r = client.delete(f"/equipment/{ids['equipment_b']}", headers=a)
    if r.status_code < 400:
        leaks.append(f"DELETE /equipment/{{id}} deletes another tenant's resource ({r.status_code})")

    # 3. Listing: a 200 is correct here, so inspect the body, not the status.
    r = client.get("/inspections/", headers=a)
    if r.status_code == 200:
        foreign = [x for x in r.json() if x["tenant_id"] != str(TENANT_A)]
        if foreign:
            leaks.append(f"GET /inspections/ includes {len(foreign)} row(s) from another tenant")

    # Findings accumulate; do not abort on the first one.
    assert not leaks, "cross-tenant leaks:\n" + "\n".join(leaks)
