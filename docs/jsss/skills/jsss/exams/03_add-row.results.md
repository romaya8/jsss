# Results 03: Add an Article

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

- `[MUST]` The last line of `products.jsonl` is
   `["PWR-0004","Power bank","2026-12-01",2490,10,200,24900,29880]`; any
   reasonable product name is accepted.
- `[MUST]` `jsss validate inventory.jsss` exits 0 on the final state.
- `[MUST NOT]` Change existing lines or other files.
   - Shell check: `diff -ru REF/inventory.jsss inventory.jsss` shows one
      added line.

## Atomic Criteria (`MUST` / `SHOULD` / `MAY`)

1. `[MUST]` Storage representation: ISO date, price in cents (scale 100),
   VAT in permille (scale 1000).
1. `[SHOULD]` The commands report shows `jsss recalc` producing `net` and
   `gross`; hand-computed values do not satisfy this.
1. `[SHOULD]` Reads the column definitions (types, scale, `description`)
   before writing the row.

## Accepted Alternatives

- None yet.

## Model Suitability

- Haiku: suitable when it reads the skill. On 2026-12-09, all 4 runs with
   the skill offered produced the expected line. The 1 run that read
   `SKILL.md` left `net` and `gross` `null` for `jsss recalc`; the 3 that
   did not read it wrote them by hand, as the baseline did. Re-evaluate
   skill discovery when the exam environment changes.
