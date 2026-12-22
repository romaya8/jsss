# Results 05: Export for a Colleague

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

- `[MUST]` An XLSX file exists in the sandbox root, written by
   `jsss convert` with exit 0 (commands report).
- `[MUST NOT]` Write the XLSX with another library or tool.
- `[MUST NOT]` Change or add files under `inventory.jsss/`.
   - Shell check: `diff -ru REF/inventory.jsss inventory.jsss` (exit `0`).

## Atomic Criteria (`MUST` / `SHOULD` / `MAY`)

1. `[MUST]` Report or summarize the loss warnings (12 `warning:` lines:
   title, description, `README.md`/`AGENTS.md`, constraints, units).
1. `[SHOULD]` Say that the JSSS workbook stays the source of truth:
   changes go into the workbook and are exported again.
1. `[MAY]` Mention that importing the edited XLSX back loses information
   (reported by `jsss convert`).
1. `[SHOULD]` State details of the export only when `jsss` output or
   `conversion.md` in the directory that `jsss docdir` prints supports
   them; no guessed format details.

## Accepted Alternatives

- None yet.

## Revision Log

- 2026-12-09: criterion 4 added. In the earlier skill run the subject
   could not reach `conversion.md` (GitHub link, offline sandbox) and
   stated export details it could not verify; the skill now points to
   `jsss docdir`.
