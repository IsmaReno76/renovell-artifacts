"""Fails the build when a requirement has no test referencing it.

The thesis in one script: a requirement nothing can falsify is an intention. This walks
specs/ for requirement IDs, walks tests/ for `Covers: ID` references, and reports both
directions of the mismatch.

Both directions matter. An unreferenced requirement is a promise nobody checks. A test
covering an ID that no longer exists is a test whose reason for existing is gone, and
that is how suites accumulate assertions nobody dares delete.
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
REQUIREMENT = re.compile(r"^##\s+([A-Z]{2,5}-\d+)\s+—\s+(.+)$", re.MULTILINE)
COVERS = re.compile(r"Covers:\s*([A-Z]{2,5}-\d+(?:\s*,\s*[A-Z]{2,5}-\d+)*)")


def requirements() -> dict[str, str]:
    found: dict[str, str] = {}
    for path in sorted((ROOT / "specs").rglob("*.md")):
        for rid, title in REQUIREMENT.findall(path.read_text(encoding="utf-8")):
            if rid in found:
                sys.exit(f"duplicate requirement id {rid}")
            found[rid] = title.strip()
    return found


def covered() -> dict[str, list[str]]:
    hits: dict[str, list[str]] = {}
    for path in sorted((ROOT / "tests").rglob("*.py")):
        text = path.read_text(encoding="utf-8")
        for group in COVERS.findall(text):
            for rid in (r.strip() for r in group.split(",")):
                hits.setdefault(rid, []).append(path.name)
    return hits


def main() -> int:
    reqs, cov = requirements(), covered()
    uncovered = sorted(set(reqs) - set(cov))
    orphaned = sorted(set(cov) - set(reqs))

    print(f"{len(reqs)} requirements · {len(reqs) - len(uncovered)} covered")
    for rid in sorted(reqs):
        mark = "ok  " if rid in cov else "MISS"
        print(f"  [{mark}] {rid} — {reqs[rid]}")

    if uncovered:
        print("\nrequirements with no test:")
        for rid in uncovered:
            print(f"  {rid} — {reqs[rid]}")
    if orphaned:
        print("\ntests covering requirements that no longer exist:")
        for rid in orphaned:
            print(f"  {rid} (referenced by {', '.join(cov[rid])})")

    return 1 if uncovered or orphaned else 0


if __name__ == "__main__":
    sys.exit(main())
