"""Tenant context. The only legitimate way to reach customer data."""
from dataclasses import dataclass
from typing import Annotated
from uuid import UUID

from fastapi import Depends, Header, HTTPException


@dataclass(frozen=True)
class TenantContext:
    tenant_id: UUID


async def require_tenant(x_tenant_id: Annotated[str, Header()]) -> TenantContext:
    try:
        return TenantContext(UUID(x_tenant_id))
    except ValueError:
        raise HTTPException(status_code=401, detail="invalid tenant")


Tenant = Annotated[TenantContext, Depends(require_tenant)]
