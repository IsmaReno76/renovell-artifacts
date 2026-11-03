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

*Artifacts are added on the day their article is published.*

## Running them

Most artifacts need Python 3.12+ and some need PostgreSQL 18. The README of each folder
says which. CI runs every folder that has a `ci.sh` against a fresh PostgreSQL 18
(see `.github/workflows/reproduce.yml`).

## Licence

MIT, see [LICENSE](LICENSE). The articles themselves are not covered by this licence.
