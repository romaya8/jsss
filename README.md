# Spreadsheet::JSSS

JSSS (JSON Spreadsheet) is an agent-first spreadsheet format. A workbook is a
directory ending in `.jsss` with an `index.json` and one JSON Lines file per
worksheet. Each line of a worksheet file is one row, stored as a JSON array.
A header row holds the column definitions: name, type, unit, scale,
constraints, description and, for calculated columns, a formula. Calculated
columns store their results, and quantities are preferably fixed-point
integers.
`Spreadsheet::JSSS` is the Perl implementation: a library and the `jsss`
command to validate, recalculate and convert workbooks.

## Why

- **Readable without tools.** `head`, `grep` and `jq` show every value,
  including calculated ones, because results are stored.
- **Reviewable diffs.** One row per line means a changed cell is a changed
  line in `git diff`.
- **Rules defined once.** A formula belongs to a column. Changing a business
  rule is one change in the header row, and `jsss recalc` updates the results.
- **Deterministic validation.** Types, constraints and stale values are
  checked by the specification's exact rules, with no spreadsheet application.
- **No binary storage.** Workbooks are plain UTF-8 text.

JSSS is not a full Excel replacement. Charts, macros, pivot tables, cross-row
or cross-sheet formulas and cell styling are out of scope.

## Example

`inventory.jsss/index.json`:

```json
{
  "format": "JSSS",
  "version": "0.2",
  "title": "Product inventory",
  "worksheets": [
    {"name": "Products", "file": "products.jsonl", "description": "Articles with stock and prices."}
  ]
}
```

`inventory.jsss/products.jsonl`:

```jsonl
[{"heading":1,"name":"sku","type":"string","nullable":false,"unique":true},{"name":"product","type":"string"},{"name":"price","type":"integer","unit":"EUR","scale":100,"description":"Unit price in euro cents."},{"name":"quantity","type":"integer","minimum":0},{"name":"vat_permille","type":"integer","scale":1000,"description":"VAT rate in permille: 200 is 20 %."},{"name":"net","type":"integer","unit":"EUR","scale":100,"formula":"price*quantity"},{"name":"gross","type":"integer","unit":"EUR","scale":100,"formula":"net+net*vat_permille/1000"}]
["BAT-0001","Battery",12999,2,200,25998,31198]
["CHG-0002","Charger",7999,3,200,23997,28796]
```

The price 12999 is 129.99 EUR. `gross` of the first row is 25998 + 25998 ×
200 / 1000 = 31197.6, stored rounded half away from zero as 31198.

## Usage

```sh
jsss validate inventory.jsss             # check; prints one diagnostic per line
jsss recalc inventory.jsss               # update calculated values in place
jsss convert inventory.xlsx inventory.jsss   # import; also .xls, .ods, .jsss.zip
jsss convert inventory.jsss inventory.xlsx   # export; also .xls, .jsss.zip
jsss help convert                        # details of one command
```

`validate` never writes. `recalc` and `convert` write nothing if validation
or evaluation fails, and `convert` refuses to replace an existing target
without `--force`.

Exit status: 0 on success (warnings allowed), 1 for validation errors, a
failed recalculation, a conversion loss with `--strict` or a conversion source
that is unreadable, unsafe or beyond the resource limits, 2 for usage errors,
3 for I/O or internal errors.
`jsss help` and `perldoc jsss` list all options.

**Run `jsss` on files from unknown sources under a memory and a time limit.**
Reading is bounded, but a small crafted workbook or spreadsheet can still
exhaust memory or run for minutes; see
[Known Limitations](docs/jsss/conversion.md#known-limitations).

```sh
timeout -k 10 300 prlimit --as=2147483648 -- jsss validate unknown.jsss
```

## Installation

Spreadsheet-JSSS is not on CPAN yet. Once it is released, install it with:

```sh
cpanm Spreadsheet::JSSS
```

Until then, install from a checkout as described below.

Perl 5.40 or later is required, the only version the tests have run on.
The `re::engine::RE2` prerequisite builds its bundled RE2 library and needs
a C++11 compiler, such as `g++` from the Debian package `build-essential`.
`XML::LibXML` needs libxml2; on Debian, install `libxml-libxml-perl` or
build it against `libxml2-dev`.

The documentation and the agent skill are installed with the module, in
the `jsss` subdirectory of the documentation directory of `Sys::Path`:
`/usr/share/doc/jsss` for a perl installed in `/usr`, otherwise
`PREFIX/share/doc/jsss` under the perl's prefix. `jsss docdir` prints it.

`./Build install` writes the documentation to the `Sys::Path` documentation
directory and records checksums in the `Sys::Path` state directory; neither
follows `--install_base` or `local::lib`. With a perl installed in `/usr`,
install as root or use a perl in your home directory, for example from
perlbrew; a `local::lib` alone does not make a non-root install work.

From a checkout or an unpacked archive, follow
[docs/jsss/development.md](docs/jsss/development.md).

## Documentation

The documents below are in `docs/jsss/` of the source and, once
installed, in the directory that `jsss docdir` prints.

- [Specification](docs/jsss/specification.md): the normative format
  definition, independent of this implementation.
- [Conversion](docs/jsss/conversion.md): how `jsss convert` maps workbooks
  to spreadsheet files and back, and how it reports losses.
- [Development](docs/jsss/development.md): build, test and fixture workflow.
- `perldoc Spreadsheet::JSSS`: the Perl API.
- [Agent skill](docs/jsss/skills/jsss/README.md): teaches AI agents to read,
  edit and convert workbooks with `jsss`; symlink
  `$(jsss docdir)/skills/jsss` into the agent's skill directory.

## See also

Related formats and tools. Some can replace JSSS, depending on what you need.

- [Table File Format](https://github.com/workspace-sh/table-file-format): a
  folder with a JSON schema and one JSON object per row. It has typed columns
  and formulas, but stores no formula results.
- [Frictionless Data Package](https://datapackage.org/standard/data-package/)
  and [Table Schema](https://datapackage.org/standard/table-schema/): JSON
  metadata, column types and constraints for tabular data, aimed at data
  exchange and validation.
- [CSV on the Web](https://www.w3.org/TR/tabular-metadata/): the W3C
  vocabulary that describes columns, datatypes and validation of CSV files.
- [Marksheet](https://github.com/mattsoldo/marksheet): a plain-text,
  Git-friendly spreadsheet format with its own syntax and a Rust
  implementation.
- [GridMD](https://github.com/fledgeling-co/gridmd): a line-oriented,
  Markdown-like spreadsheet format with one cell per line, aiming at full XLSX
  fidelity.
- CSV and TSV: the simplest text tables, without native types, column
  metadata or formulas.
- [SQLite](https://sqlite.org/): typed data and queries in a binary file
  instead of plain text.
- XLSX and ODS: full spreadsheet features in complex, application-oriented
  files.
- [SheetJS](https://sheetjs.com/) and
  [Jspreadsheet](https://bossanova.uk/jspreadsheet/): JavaScript libraries,
  the first to read and convert spreadsheet files, the second to build
  spreadsheet interfaces in a browser.

## Author and license

Written by Romaya. Contributors: Jozef Kutej (code, patches, bug reports,
questions and suggestions).

MIT. See the `LICENSE` file of the distribution.
