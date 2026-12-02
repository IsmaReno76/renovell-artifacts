# Capability: tenant isolation

Every requirement below has an ID. Every ID must be referenced by at least one test, or
`check_specs.py` fails the build. That is what makes this a specification rather than a
description.

## TI-1 — No route reaches tenant data without tenant context

Any route not on the explicit public allowlist must resolve `require_tenant` somewhere in
its dependency tree.

**Scenario:** a route is added without the dependency → the sweep lists it and CI fails.

## TI-2 — No route returns, deletes or modifies another tenant's rows

**Scenario:** authenticate as tenant A, request a resource owned by tenant B → 404. For a
listing, a 200 whose body contains no foreign rows.

## TI-3 — The route enumeration itself is verified

The sweep must assert it found at least N routes. A flattening that silently returns zero
makes every other assertion vacuous.

**Scenario:** the enumeration returns fewer routes than expected → CI fails.

## TI-4 — RLS fails closed on a pooled connection

The policy must survive a connection whose custom setting reverted to the empty string
after a previous transaction committed.

**Scenario:** commit a transaction that set the tenant, then query again on the same
connection without setting it → zero rows, no exception.
