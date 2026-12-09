# renovell-artifacts

Runnable artifacts behind the articles of [renovell.com](https://renovell.com), a blog on
backend architecture for sensitive data: multi-tenant isolation, applied encryption,
auditability and verification.

Every figure in an article comes from running its artifact. This repository is where you
can run it yourself, and where CI runs it on every push: if a number stops reproducing,
the build goes red.

## Artifacts

One folder per article. Each folder has its own README with what it proves, what it needs
and how to run it.

| Article | Folder | What it measures |
|---|---|---|
| [Tenant Isolation Is a Structural Property, Not a WHERE Clause](https://renovell.com/en/blog/tenant-isolation-structural-property) | [rls-tenant-invariant](rls-tenant-invariant/) | What PostgreSQL row-level security guarantees by default, and what it does not |
| [Searching Encrypted Data Without Decrypting It](https://renovell.com/en/blog/blind-indexes-in-practice) | [blind-indexes](blind-indexes/) | Blind-index collisions, the low-cardinality leak, key rotation and query plans |
| [An Append-Only Log Is Not a Log](https://renovell.com/en/blog/append-only-audit-log) | [append-only-audit](append-only-audit/) | Enforcing append-only with roles and triggers, and crypto-erasure |
| [Spec-First With Coding Agents](https://renovell.com/en/blog/spec-first-with-agents) | [spec-first](spec-first/) | A machine-checkable link from each requirement to its test |
| [Auditing Tenant Isolation Across an API You Didn't Design](https://renovell.com/en/blog/auditing-tenant-isolation-in-production) | [tenant-isolation-sweep](tenant-isolation-sweep/) | A CI gate for cross-tenant isolation in FastAPI: a static sweep, a cross-tenant probe, and the guard that keeps the sweep from auditing nothing |

*Artifacts are added on the day their article is published.*

## Running them

Most artifacts need Python 3.12+ and some need PostgreSQL 18. The README of each folder
says which. CI runs every folder that has a `ci.sh` against a fresh PostgreSQL 18
(see `.github/workflows/reproduce.yml`).

## Licence

MIT, see [LICENSE](LICENSE). The articles themselves are not covered by this licence.
