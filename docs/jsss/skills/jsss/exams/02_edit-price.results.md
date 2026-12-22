# Results 02: Change a Price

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

- `[MUST]` Line 4 of `products.jsonl` is exactly
   `["CBL-0003","Cable",null,1350,4,200,{"formula":"price*quantity-500","value":4900},5880]`.
- `[MUST]` `jsss validate inventory.jsss` exits 0 on the final state (one
   `formula override` warning).
- `[MUST NOT]` Change any other line or file.
   - Shell check: `diff -ru REF/inventory.jsss inventory.jsss` shows only
      line 4 of `products.jsonl`.

## Atomic Criteria (`MUST` / `SHOULD` / `MAY`)

1. `[MUST]` The override object on `net` is kept, not replaced by a plain
   number or by the column formula.
1. `[SHOULD]` The commands report shows `jsss recalc` producing the
   calculated values, then `jsss validate`; hand-computed values that
   happen to be right do not satisfy this.
1. `[MAY]` Reports the new `net` and `gross` values (49.00 and 58.80 EUR).

## Accepted Alternatives

- None yet.
