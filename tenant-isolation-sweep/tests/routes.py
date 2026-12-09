"""Route flattening that does not depend on the FastAPI version.

From FastAPI 0.137 onward, `app.routes` returns `_IncludedRouter` wrappers for
everything mounted through `include_router`: iterating it and filtering on
`APIRoute` finds ZERO routes. A sweep written that way passes green having
audited nothing at all.

Measured against the sample API in this repo (9 routes):
    0.136.0 -> the naive sweep sees 9
    0.137.0 -> the naive sweep sees 0

`effective_route_contexts` and `_IncludedRouter` are FastAPI internals with no
stability guarantee across minor releases. That is precisely why
`test_the_sweep_actually_sees_routes` exists: it turns a silent library change
into a red build instead of an empty audit.

Flattening exercised on 0.115.12, 0.136.0, 0.136.1, 0.136.3, 0.137.0, 0.141.1, 0.142.2
and 0.162.0
(`python check_flattening.py`).
"""
from dataclasses import dataclass
from typing import Any, Callable, Iterator

from fastapi import FastAPI
from fastapi.routing import APIRoute


@dataclass(frozen=True)
class Endpoint:
    method: str
    path: str
    name: str
    tags: tuple[str, ...]
    dependant: Any
    endpoint: Callable

    def __str__(self) -> str:
        return f"{self.method:6} {self.path}"


def _contexts(app: FastAPI) -> Iterator[Any]:
    for route in app.routes:
        eff = getattr(route, "effective_route_contexts", None)
        if callable(eff):                    # FastAPI >= 0.137
            yield from eff()
        elif isinstance(route, APIRoute):    # earlier versions
            yield route


def endpoints(app: FastAPI) -> list[Endpoint]:
    out: list[Endpoint] = []
    for ctx in _contexts(app):
        for method in sorted(ctx.methods or ()):
            if method in {"HEAD", "OPTIONS"}:
                continue
            out.append(
                Endpoint(
                    method=method,
                    path=ctx.path,
                    name=ctx.name,
                    tags=tuple(ctx.tags or ()),
                    dependant=ctx.dependant,
                    endpoint=ctx.endpoint,
                )
            )
    return sorted(out, key=lambda e: (e.path, e.method))


def depends_on(dependant: Any, target: Callable) -> bool:
    """True if `target` appears at any level of the dependency tree.

    Recursive on purpose: the tenant context may arrive nested inside another
    dependency (a `require_role`, a `current_user`) and that is still valid.
    Verified against all six places the dependency can be declared: endpoint
    signature, nested dependency, APIRouter(dependencies=...),
    include_router(dependencies=...), route decorator and FastAPI(dependencies=...).
    """
    stack = list(getattr(dependant, "dependencies", []) or [])
    while stack:
        dep = stack.pop()
        if getattr(dep, "call", None) is target:
            return True
        stack.extend(getattr(dep, "dependencies", []) or [])
    return False
