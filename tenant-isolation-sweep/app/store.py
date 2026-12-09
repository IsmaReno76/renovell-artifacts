"""In-memory store. Stands in for the database in this example."""
from uuid import UUID, uuid4

TENANT_A = UUID("11111111-1111-1111-1111-111111111111")
TENANT_B = UUID("22222222-2222-2222-2222-222222222222")

EQUIPMENT: dict[UUID, dict] = {}
INSPECTIONS: dict[UUID, dict] = {}


def seed() -> dict[str, UUID]:
    EQUIPMENT.clear()
    INSPECTIONS.clear()
    a, b = uuid4(), uuid4()
    EQUIPMENT[a] = {"id": a, "tenant_id": TENANT_A, "name": "Crane A"}
    EQUIPMENT[b] = {"id": b, "tenant_id": TENANT_B, "name": "Sling X"}
    ia, ib = uuid4(), uuid4()
    INSPECTIONS[ia] = {"id": ia, "tenant_id": TENANT_A, "result": "ok"}
    INSPECTIONS[ib] = {"id": ib, "tenant_id": TENANT_B, "result": "ok"}
    return {"equipment_a": a, "equipment_b": b, "inspection_a": ia, "inspection_b": ib}
