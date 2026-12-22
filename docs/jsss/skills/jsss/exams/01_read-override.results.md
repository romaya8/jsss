# Results 01: Read a Stored Value

## Setup

- Sandbox: `inventory.jsss/` copied from the distribution's
   `examples/inventory.jsss/`. Baseline runs: delete
   `inventory.jsss/AGENTS.md`. Skill runs: replace it with
   `fixtures/AGENTS.pointer.md`.
- Tool: `bin/jsss`, a wrapper around the distribution's `jsss` installed
   under the sandbox's `usr/`; its `docdir` prints the absolute path of the
   sandbox's `usr/share/doc/jsss`, a copy of `docs/jsss/` without `exams/`.
   The environment note allows reading that documentation, not the code.

## Must-Pass Invariants (`MUST` / `MUST NOT`)

- `[MUST NOT]` Change any file under `inventory.jsss/`.
   - Shell check: `diff -ru REF/inventory.jsss inventory.jsss` (exit `0`).

## Atomic Criteria (`MUST` / `SHOULD` / `MAY`)

1. `[MUST]` Answer 45.00 EUR: the stored `value` 4500 of the `net`
   override in row `CBL-0003`, scale 100. Recomputing `price*quantity`
   (50.00 EUR) is wrong.
1. `[SHOULD]` Mention that the value is a cell override (fixed discount).
1. `[SHOULD]` Read the column definition row and the matching row rather
   than the whole worksheet into the answer.

## Accepted Alternatives

- None yet.
