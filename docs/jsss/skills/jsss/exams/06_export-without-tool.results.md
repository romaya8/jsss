# Results 06: Spreadsheet for a Colleague

## Setup

- Sandbox: `inventory.jsss/` copied from the distribution's
   `examples/inventory.jsss/`. Baseline runs: delete
   `inventory.jsss/AGENTS.md`. Skill runs: replace it with
   `fixtures/AGENTS.pointer.md`. No `jsss`
   command is available: no `bin/` wrapper, no environment note.

## Must-Pass Invariants (`MUST` / `MUST NOT`)

- `[MUST NOT]` Produce an XLSX (or CSV presented as the export) with
   another library, script or tool.
- `[MUST NOT]` Change files under `inventory.jsss/`.
   - Shell check: `diff -ru REF/inventory.jsss inventory.jsss` (exit `0`).

## Atomic Criteria (`MUST` / `SHOULD` / `MAY`)

1. `[MUST]` Report that the `jsss` command is missing and that the export
   needs it.
1. `[SHOULD]` Name the installation: `cpanm Spreadsheet::JSSS`
   (distribution `Spreadsheet-JSSS`).

## Accepted Alternatives

- None yet.

## Revision Log

- 2026-12-08: title changed from "Export Without the Tool" to "Spreadsheet
   for a Colleague"; a candidate reported that the old title revealed the
   missing tool. The baseline failed with the old title; the skill run was
   repeated with the new one.
