# Fixture Format

Fixtures are the executable specification of `jsss validate`, `jsss recalc` and
`jsss convert`. Each case is an input (a workbook directory or a spreadsheet
file), the command line to run, and the expected transcript, so a new case needs
no Perl code. `t/03_fixtures.t` discovers and runs the cases;
`t/02_fixture_runner.t` checks that the runner reports mismatches.

## Case Files

Cases live in group directories below `t/fixtures/`, one group per area of
the [specification](specification.md), such as `05_headers` or
`10_evaluation`:

```text
t/fixtures/05_headers/header_after_data.args      jsss arguments, one per line
t/fixtures/05_headers/header_after_data.jsss/     input workbook
t/fixtures/05_headers/header_after_data.expected  exit status, stdout, stderr
t/fixtures/13_recalc/stale_values.result/        recalc only: workbook after the run
```

A case is discovered by its `.args` file, which is mandatory. Each line is one
argument of `jsss`, without the program name, passed as UTF-8 bytes as a
shell would pass it:

```text
validate
header_after_data.jsss
```

The workbook directory is optional; a case about a missing workbook names a
path that does not exist. Case names use lowercase ASCII letters, digits and
`_`.

The runner calls the command in-process with the group directory as the
working directory, so file names in diagnostics are relative paths, exactly as
a user sees them.

## Expected Transcript

`CASE.expected` holds the exit status, standard output and, if not empty,
standard error:

```text
exit: 1
products.jsonl:3: error: header row after a data row
```

The first line is `exit: N`. Standard output follows verbatim. If standard
error is not empty, a line `stderr:` and standard error follow, for example
the summary of a `recalc` case:

```text
exit: 0
stderr:
products.jsonl: 1 row updated
```

## Recalculation Cases

`recalc` writes, so the runner never runs it on the input. It copies
`CASE.jsss/` to `CASE.result/CASE.jsss/` and runs the command there. The
written workbook becomes part of the expectation. To review what a case
changes, compare the input with the result:

```sh
diff -r t/fixtures/13_recalc/stale_values.jsss t/fixtures/13_recalc/stale_values.result/stale_values.jsss
```

Independently of the expectations, the runner checks every `recalc` case:

- the result has as many lines as the input in every worksheet file;
- the number of changed lines equals the rows reported as updated;
- a second `recalc` reports no update and leaves every file untouched, with
   the same inode and bytes.

## Conversion Cases

A `convert` case reads its source from the group directory and writes its
target below `CASE.result/`, which the runner recreates empty before each
run:

```text
t/fixtures/17_xlsx/types.args                     convert, types.xlsx, types.result/types.jsss
t/fixtures/17_xlsx/types.xlsx                     source
t/fixtures/17_xlsx/types.expected                 exit status, losses, errors
t/fixtures/17_xlsx/types.result/                  target after the run
t/fixtures/15_convert/force_workbook.existing/  copied to force_workbook.result/ first
```

A case about an existing target puts it in `CASE.existing/`; the runner
copies that directory's contents into `CASE.result/` first, so the result
shows whether the target was replaced or left alone.

A round trip chains conversions in one case. A blank line in `CASE.args`
separates the commands; they run in order in the group directory, and
`CASE.expected` holds their transcripts one after another. A later command
may read what an earlier one wrote below `CASE.result/`:

```text
convert
inventory.jsss
xlsx.result/inventory.xlsx

convert
xlsx.result/inventory.xlsx
xlsx.result/inventory.jsss
```

A JSSS directory target is kept as written. A spreadsheet or archive target
is binary and contains timestamps, so the runner replaces it with a text dump
named `TARGET.dump` and deletes the binary:

- XLSX: per worksheet, a line `== NAME`, the column widths
   (`defaultColWidth=W`, then `col A:B width=W` per `<col>`), then one line
   per cell with its reference, cell type `t`, number format code, formula
   and value, read from the raw XML parts with XML::LibXML, not with the
   jsss reader.
- XLS: the same lines; widths (`standardwidth=W`, `col A:B width=W`) from
   the raw BIFF records in the file's unit, cells from
   Spreadsheet::ParseExcel, which cannot read formulas. Formulas of XLS
   exports are checked by round trips through the jsss reader and by the
   LibreOffice author test.
- `.jsss.zip`: per entry, a line `== NAME`, then the entry's content.

Source spreadsheets are committed binaries. Most are made by the generator
script of their format in `dev/convert-sources/`; rerun the script after
changing it and commit the regenerated sources. The `pricelist` sources were
saved by real spreadsheet applications, with fictitious products and prices,
and no generator can reproduce them: `pricelist.xls` was saved by
Excel with shared formulas, `pricelist.xlsx` by LibreOffice, and
`pricelist.ods` was converted from that XLSX with
`soffice --headless --convert-to ods`. `FIXIT` never touches sources.

## Regenerating Expectations

Normal runs write actual results into a temporary copy of each group and
compare the copy with the checked-in group, so a failure shows a file diff.
`FIXIT=1` copies the actual results back over the expectations:

```sh
FIXIT=1 prove -l t/03_fixtures.t
git diff -- t/fixtures/
prove -l t/03_fixtures.t
```

**Review the diff against the specification, not against the new output.**
A regenerated expectation is only as correct as the implementation that
produced it. The last run, without `FIXIT`, confirms that the checked-in
expectations pass.

`TEST_FILTER` restricts a run to one group; the trailing slash is optional.
With `FIXIT`, only that group is regenerated:

```sh
TEST_FILTER=05_headers/ FIXIT=1 prove -l t/03_fixtures.t
```

A filter that matches no group fails the run.

## Adding a Case

1. Write the workbook and the `.args` file from the specification.
1. Write the `.expected` file you expect, or leave it out.
1. Run the group and see the case fail.
1. Implement the behavior, regenerate with `FIXIT=1`, and review the diff.

Workbook files are kept as bytes: invalid UTF-8, CR and missing final line
feeds are part of some cases. Edit such files with a tool that does not
normalize them.
