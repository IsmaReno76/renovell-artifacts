# Tenant isolation as a structural property · PostgreSQL 18

Companion artifact for the article [*Tenant Isolation Is a Structural Property, Not a WHERE Clause*](https://renovell.com/en/blog/tenant-isolation-structural-property) (in Spanish: [*El límite de tenant no es una condición, es un invariante*](https://renovell.com/es/blog/limite-de-tenant-invariante)).

One SQL script that checks, with assertions, what row-level security does and does not
guarantee by default. If PostgreSQL behaves differently from what the article says, the
script stops with `ASSERTION FAILED` and exit code 3.

## Run it

Needs a superuser on an empty database: the script creates two roles (`rti_owner`,
`rti_app`, neither a superuser nor `BYPASSRLS`) and drops them at the end.

```bash
createdb rti
psql -X -v ON_ERROR_STOP=1 -d rti -f rls_tenant_invariant.sql
```

Or with Docker:

```bash
docker run -d --name pg18 -e POSTGRES_PASSWORD=pg postgres:18
docker exec pg18 createdb -U postgres rti
docker exec -i pg18 psql -X -U postgres -v ON_ERROR_STOP=1 -d rti < rls_tenant_invariant.sql
```

## What it checks

| # | Finding | Expected |
|---|---|---|
| 1 | `ENABLE ROW LEVEL SECURITY` does not apply to the table owner | owner sees 3 of 3 rows; with `FORCE`, 2 |
| 2 | `set_config(..., true)` is local to the transaction | fresh connection: `NULL`, 0 rows; after `COMMIT`: `''`, not `NULL` |
| 3 | Plain `SET` survives the transaction | the next request, with no tenant set, sees tenant 2's row |
| 4 | Without `nullif`, `''::uuid` breaks the reused connection | `invalid input syntax for type uuid: ""`; with `nullif`, 0 rows |
| 5 | `current_setting` is `STABLE` | `provolatile = s` |

Run it as a superuser but read the results as the two roles: a superuser bypasses RLS
even with `FORCE`, so running the queries as `postgres` would prove nothing.

Verified on PostgreSQL 18.4.

## CI

`ci.sh` creates a throwaway database, runs the script against the PostgreSQL 18 at
`$PGHOST` (standard libpq variables, superuser) and fails if any assertion fails or any value
the article quotes (3 of 3 rows without `FORCE`, 2 with it, `NULL` then `''`, the leak of plain
`SET`, the `uuid` error without `nullif`, 0 rows with it, `provolatile = s`) is not printed.
