"""Sample API with 9 routes. All correct — see main_vulnerable_example.py."""
from uuid import UUID

from fastapi import APIRouter, FastAPI, HTTPException

from .store import EQUIPMENT, INSPECTIONS
from .tenancy import Tenant

public = APIRouter(tags=["public"])
equipment = APIRouter(prefix="/equipment", tags=["tenant-data"])
inspections = APIRouter(prefix="/inspections", tags=["tenant-data"])


# --- legitimately public ------------------------------------------------------
@public.get("/health")
async def health():
    return {"status": "ok"}


@public.post("/auth/login")
async def login():
    return {"token": "..."}


# --- tenant-scoped ------------------------------------------------------------
@equipment.get("/")
async def list_equipment(ctx: Tenant):
    return [e for e in EQUIPMENT.values() if e["tenant_id"] == ctx.tenant_id]


@equipment.post("/")
async def create_equipment(ctx: Tenant):
    return {"ok": True, "tenant_id": ctx.tenant_id}


@equipment.get("/{equipment_id}")
async def get_equipment(equipment_id: UUID, ctx: Tenant):
    row = EQUIPMENT.get(equipment_id)
    if not row or row["tenant_id"] != ctx.tenant_id:
        raise HTTPException(404)
    return row


@equipment.delete("/{equipment_id}")
async def delete_equipment(equipment_id: UUID, ctx: Tenant):
    row = EQUIPMENT.get(equipment_id)
    if not row or row["tenant_id"] != ctx.tenant_id:
        raise HTTPException(404)
    del EQUIPMENT[equipment_id]
    return {"deleted": True}


@inspections.get("/")
async def list_inspections(ctx: Tenant):
    return [i for i in INSPECTIONS.values() if i["tenant_id"] == ctx.tenant_id]


@inspections.get("/{inspection_id}")
async def get_inspection(inspection_id: UUID, ctx: Tenant):
    row = INSPECTIONS.get(inspection_id)
    if not row or row["tenant_id"] != ctx.tenant_id:
        raise HTTPException(404)
    return row


@inspections.post("/{inspection_id}/report")
async def report(inspection_id: UUID, ctx: Tenant):
    row = INSPECTIONS.get(inspection_id)
    if not row or row["tenant_id"] != ctx.tenant_id:
        raise HTTPException(404)
    return {"pdf": "..."}


def create_app() -> FastAPI:
    app = FastAPI()
    app.include_router(public)
    app.include_router(equipment)
    app.include_router(inspections)
    return app


app = create_app()
