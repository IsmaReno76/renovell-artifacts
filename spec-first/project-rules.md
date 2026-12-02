# Project rules

Read this before writing code. It is short on purpose: rules nobody reads are decoration.

## Non-negotiable invariants

These are not preferences. Violating one is a defect regardless of whether tests pass.

1. **No data access without tenant context.** `get_session` is not a public dependency.
   What gets injected is a session already scoped to a tenant. If you need a route with
   no tenant, add it to the allowlist in `tests/test_tenant_isolation.py` with a written
   reason, in a diff someone reviews.
2. **Every query runs inside a transaction.** RLS uses a transaction-local setting; a
   query outside a transaction reads whatever the pooled connection was left with.
3. **Value objects cannot be constructed invalid.** Including through `pickle`, `copy`
   and ORM hydration, which never call `__init__`. See `domain/values.py`.
4. **`model_construct` is banned.** It skips validation by design, and no runtime
   assertion can catch it. A test greps for it.
5. **Nothing gets deleted from the audit log.** Erasure requests are satisfied by
   destroying the subject's key, not the row.

## What you may not decide alone

Stop and ask. These are not slow because of process; they are slow because being wrong
is expensive and hard to reverse.

- Anything crossing a trust boundary: a new entry path into the domain, a new adapter,
  a new external consumer.
- Database schema, migrations, indexes on large tables.
- Anything touching a key, a `tenant_id`, or the audit log.
- Adding a dependency.

## Verification loop

Run in this order. Do not report work as done before the last one passes.

```bash
ruff format . && ruff check .
mypy .
python check_specs.py        # every requirement has a test
pytest -q                    # includes the isolation sweep
```

A green run is the minimum, not the goal. Whether the change is correct is a separate
question, and it is answered by reading the diff.

## Writing requirements

Requirements live in `specs/` with an ID and are referenced from tests by
`Covers: ID`. `check_specs.py` fails the build in both directions: a requirement with no
test, and a test covering an ID that no longer exists.

A requirement that nothing can falsify is not a requirement. It is an intention.

| Not a requirement | A requirement |
|---|---|
| "queries should be efficient" | "the subject lookup uses `idx_subject`; a plan with `Seq Scan` fails the test" |
| "handle errors properly" | "an unset tenant returns zero rows and raises no exception" |
| "the code should be clean" | (delete it: it is not verifiable, so it does not belong here) |

## Diff size

If a change exceeds roughly 400 lines, split it. A diff that large does not get reviewed;
it gets approved. That applies to changes written by a person too — the limit is about
what a reviewer can hold in their head, not about who typed it.

## Context

Give the task, the relevant invariants and the files involved. Do not paste the whole
codebase: past a point, more context produces worse results, not better ones.
