---
name: jsss
description: >-
  Use when reading, editing, validating, recalculating or converting a JSSS
  (JSON Spreadsheet) workbook: a directory ending in `.jsss` with `index.json`
  and `.jsonl` worksheets, a `.jsss.zip` archive, or a request to import or
  export XLSX, XLS or ODS files to or from JSSS. Not for spreadsheet files
  unrelated to JSSS.
---

# JSSS Workbooks

A JSSS workbook is plain text: `index.json` lists the worksheets, and each
`.jsonl` worksheet holds one JSON array per line. The installed `jsss`
command validates, recalculates and converts it. Use the command; never
reimplement what it does.

## Tool First

Run `jsss --version` before the first `jsss` task. If the command is
missing, stop and report that the task needs it, installable with
`cpanm Spreadsheet::JSSS`. Do not write XLSX, XLS or ODS files with another
library, compute calculated values in a script, or hand-check the format
instead: those results silently diverge from the specification.

Look up details instead of guessing:

- `jsss help COMMAND`: options and exit status of one command.
- `jsss docdir` prints the directory of the installed documentation:
   - `specification.md`: column definitions, data types, fixed-point
      numbers, patterns, formulas, overrides.
   - `conversion.md`: what each format keeps or loses, resource limits.

## Reading

1. Read the workbook's `AGENTS.md`, and `README.md` when the purpose
   matters.
1. Read `index.json` to find the worksheet file.
1. Read the header rows with `head`: the row whose first cell has
   `"heading":1` defines the columns (name, type, `unit`, `scale`,
   `description`, `formula`); rows with `heading` 2 or more are titles.
1. Find data rows with `grep` or `jq -c`; do not load a large worksheet
   whole.

Calculated values are stored: read them, do not recompute them. A cell
object `{"formula":…,"value":…}` is an override; its `value` is the
result. Divide an integer by the column's `scale` for display: 12999 with
`scale` 100 is 129.99. `[]` is a blank separator row.

## Editing

1. Read the column definitions of every column you touch.
1. Write input values in storage form: integers times `scale`, dates as
   ISO 8601 (`2026-12-01`) whatever `display` says, `null` for empty.
1. Never write calculated values yourself, also not in new rows: leave
   those cells `null` (or omit them at the end of the row).
1. Add an override only when the user explicitly asks for an exception,
   always as `{"formula":…,"value":…}`, and say that `validate` reports it
   as a warning. A plain number that differs from the formula result is a stale
   error.
1. Change only the rows you need, one row per line. A `pattern` follows
   the specification's Patterns section (for example, no `\s`).
1. Run `jsss recalc WORKBOOK`, then `jsss validate WORKBOOK`. The edit is done
   only when both exit 0; read the warnings. Review `git diff` when the workbook
   is under version control.

Under pressure to make a calculated cell "show" a number, change the input
that explains it or ask; do not hand-edit the stored result.

## Converting

`jsss convert SOURCE TARGET` takes formats from the suffixes (`.jsss`,
`.jsss.zip`, `.xlsx`, `.xls`; `.ods` as source only).

- Every loss is a `warning:` line on standard output, exit 0; pass them on
   to the user. `--strict` turns losses into errors; `--force` replaces an
   existing target.
- The JSSS workbook stays the source of truth: edit it and export again.
   Importing an edited export loses information; read its warnings.
- For files from unknown sources, run the command under `timeout` and
   `prlimit --as`, as the conversion document's Resource Limits describe.

Exit status of every command: 0 success (warnings allowed), 1 validation
or source errors (nothing written), 2 usage, 3 I/O or internal error. Rely
on exit status, location and severity; message texts may change.
