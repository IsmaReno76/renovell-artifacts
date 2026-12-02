# Spec-first with agents · Python

Companion artifact for the article [*Spec-First With Coding Agents: Making Invariants Machine-Checkable*](https://renovell.com/en/blog/spec-first-with-agents) (in Spanish: [*Especificar antes de generar: qué cambia en el diseño cuando escribe un agente*](https://renovell.com/es/blog/especificar-antes-de-generar)).

Two things: a rules file template, and a script that makes the requirement-to-test link
machine-checkable.

## Run it

```bash
python check_specs.py
```

No dependencies. Exit code 1 when anything is missing, 0 when nothing is.

## Files

| File | What it is |
|---|---|
| `check_specs.py` | 65 lines. Walks `specs/` for requirement IDs and `tests/` for `Covers:` references |
| `project-rules.md` | The rules file template: invariants, what not to decide alone, the verification loop |
| `specs/tenant-isolation.md` | Four requirements with IDs, each with its falsifying scenario |
| `tests/test_isolation.py` | Tests carrying `Covers: ID` in their docstring |

## It checks both directions

Remove the test for `TI-4`:

```text
4 requirements · 3 covered
  [MISS] TI-4 — RLS fails closed on a pooled connection
exit code: 1
```

Add a test covering a `TI-9` that does not exist:

```text
tests covering requirements that no longer exist:
  TI-9 (referenced by test_isolation.py)
exit code: 1
```

The second direction is the one almost nobody implements, and it is how a suite
accumulates assertions nobody dares remove because nobody remembers what they protected.

## The point

A requirement nothing can falsify is not a requirement, it is an intention. This script
is that sentence made executable.

Verified on Python 3.12.3.

## CI

`ci.sh` checks `4 requirements · 4 covered` with exit 0 and `pytest` passing (the only place
pytest is needed), then, on a temporary copy, that removing the `TI-4` test gives
`4 requirements · 3 covered` and exit 1, and that a test covering a non-existent `TI-9` also exits 1.
