# Conversion

How `jsss convert` maps JSSS workbooks to spreadsheet files and back. The
format itself is defined in the [specification](specification.md); command
syntax and exit statuses are in the `jsss` manual page (`jsss help convert`).

JSSS represents typed tables, column formulas and their values. Spreadsheet
files carry much more. A conversion therefore either preserves a value
exactly or reports what it could not preserve; it never claims a lossless
result after dropping information.

## Formats

The format of SOURCE and TARGET is inferred from the name:

| Name | Format | Source | Target |
| --- | --- | --- | --- |
| `*.jsss` | JSSS workbook directory | yes | yes |
| `*.jsss.zip` | JSSS workbook archive | yes | yes |
| `*.xlsx` | Office Open XML spreadsheet | yes | yes |
| `*.xls` | Excel 97–2003 spreadsheet | yes | yes |
| `*.ods` | OpenDocument spreadsheet | yes | no |

One side is a JSSS workbook or archive. Other combinations, unknown names and
an `.ods` target are usage errors (exit status 2).

XLS import reads formulas from the token arrays of the file; see
[Formulas](#formulas). No Perl library writes ODS, so ODS is a source
format only.

## Writing the Target

- An existing target is a usage error unless `--force` is given. With
   `--force`, an existing directory is replaced only if it is a JSSS
   workbook (it contains `index.json`).
- The target is written to a temporary name next to it, starting with `.`,
   and renamed when complete. A failed conversion leaves no target and
   leaves an existing one unchanged.
- A conversion interrupted by `SIGHUP`, `SIGINT` or `SIGTERM` deletes its
   temporary files and leaves either the old state or the complete new
   target. It reacts only after the library call it is in returns, which can
   take minutes for a crafted source. `SIGKILL` stops it at once but leaves
   the temporary directory, `.TARGET.XXXXXXXX` next to the target.
- With `--force`, the existing target is first renamed to a temporary name,
   the new target is renamed into place, and only then is the old one
   deleted. If the second rename fails, the old target is renamed back; if
   that fails too, the error names where the old target was left.
- A JSSS source must validate without errors. A JSSS target is validated
   before it is renamed into place.
- A source that cannot be read as its format, an unsafe archive and a source
   beyond the [resource limits](#resource-limits) are errors reported on
   standard output as `FILE: error: MESSAGE`, with exit status 1. Nothing is
   written.

## Loss Reports

Every piece of information that the target cannot represent is reported as a
warning on standard output, with its location in the source:

```text
FILE:WORKSHEET:CELL: warning: MESSAGE
```

`FILE` is the source file or workbook, `WORKSHEET` the worksheet name, and
`CELL` an A1 address (`D7`), a column (`D`) or empty for worksheet-wide
losses. A `FORMULA` or error `VALUE` longer than 100 characters is shortened
to its first 100 characters followed by `…`. Control characters are escaped
as in every [diagnostic](specification.md#diagnostics). Examples:

```text
inventory.xlsx:Products:F9: warning: formula SUM(F2:F8) not supported, value kept
inventory.xlsx:Products:: warning: chart not converted
inventory.jsss:Products:C: warning: column description not exported
```

The messages, by the location they carry:

| Location | Message |
| --- | --- |
| cell | `formula FORMULA not supported, value kept` |
| cell | `formula FORMULA kept as override` |
| cell | `error value VALUE imported as null` |
| cell | `formula FORMULA without cached value, imported as null` |
| cell | `formula FORMULA not exported, value kept` |
| cell | `merged cells RANGE not converted, value kept` |
| cell | `comment not converted` |
| cell | `time zone offset OFFSET not converted, local time kept` |
| column | `formulas not available in XLS, values kept` |
| column | `formula FORMULA does not reproduce the cached values, values kept` |
| column | `formula FORMULA rounded to N decimals` |
| column | `formula FORMULA on empty rows, imported as empty` |
| column | `column width not converted` |
| column | `formula FORMULA not exported, values kept` |
| column | `types TYPE and TYPE conflict, worksheet imported headerless` |
| column | `no fixed scale fits, imported as number` |
| column | `integer outside ±(2^53−1), imported as string` |
| column | `fractional seconds, imported as string` |
| column | `currency SYMBOL not recognized, no unit set` |
| column | `column PROPERTY, … not exported` |
| column | `time zone ZONE not stored` |
| worksheet | `FEATURE not converted` |
| worksheet | `workbook PROPERTY, … not exported` |
| worksheet | `worksheet PROPERTY, … not exported` |
| worksheet | `file NAME not exported` |

`FEATURE` is one of `chart`, `drawing`, `image`, `embedded object`,
`pivot table`, `macros`, `external data connection`,
`conditional formatting`, `data validation`, `visual formatting`. Each is
reported once per worksheet; `macros` and `external data connection`, which
belong to the whole file, are reported on the first worksheet, as are the
`workbook` and `file` losses of an export.

Without `--strict`, the conversion completes and exits with status 0. With
`--strict`, any loss is an error: it is reported with `error:` in place of
`warning:`, nothing is written, and the exit status is 1.

## Import

Import turns each worksheet of a spreadsheet into a JSSS worksheet, in the
original worksheet, row and column order. XLSX is read in its transitional
and its strict form. A chart sheet becomes an empty worksheet with a
`chart` loss; a macro or dialog sheet becomes an empty worksheet with a
`macros` loss.

Each worksheet keeps its name; its file is named after it: lowercase, every
run of characters outside `a-z0-9` replaced by `_`, at most 64 characters,
`sheet` when nothing remains, and duplicates numbered (`sales.jsonl`,
`sales_2.jsonl`).

### Header and Types

- If the first row consists of text cells and empty cells, holds at least two
   text cells (one in a worksheet with a single column), has no empty cell after
   its last text cell, and its texts are distinct, it becomes the column
   definition row. A single title cell, such as `Stock list 2026` in A1 above
   the real header, is not a header. Each cell text becomes the column `title`;
   the `name` is derived from it: lowercase, every run of characters outside
   `a-z0-9` replaced by `_`, a leading digit prefixed with `_`, and duplicates
   numbered (`price`, `price_2`). An empty heading cell gives `"title":""` and
   the name `column_` followed by the lowercase column letter (`column_e`).
- Each column's `type` is inferred from all its data cells: text gives
   `string`, booleans give `boolean`, numbers give `integer` or `number`
   (see below), and date, time and date-time cells give `date`, `time` and
   `timestamp`. Empty cells do not affect the type. A column with no values
   becomes `string`.
- Times and date-times with fractions of a second have no JSSS type; such a
   column becomes `string` with ISO 8601 text and is reported.
- Spreadsheet date-time values have no time zone. They are read as UTC, and
   a `timestamp` column gets `"timezone":"UTC"`. A date or time cell
   written with a UTC offset other than `Z` keeps its local time; the
   offset is reported. Workbooks using the 1904
   date system are read in that system.
- An ODS duration that is negative or a day or longer is not a time of
   day; it is imported as a number of days (`PT36H` gives 1.5).
- Text stays text: `"0815"` is imported as a string, never as a number.
   Spaces, tabs and line breaks in cell text are kept as written.
- A formula cell without a cached value, as some generators write it, has
   no value to import: it is imported as `null` and reported.
- A boolean cell gives a boolean, never the text `TRUE`. An error cell
   (`#DIV/0!`) has no JSSS value: it is imported as `null`, does not affect
   the type, and is reported.
- If the cells of a column disagree on a type, the converter does not invent
   one. The worksheet is imported headerless, with the first row as ordinary
   data, and the conflict is reported for that column.
- A worksheet whose first row is not a header is imported headerless.
- JSSS text holds no surrogate or noncharacter code points, such as U+FFFF.
   A source with one in a worksheet name, cell text or number format is an
   error that names the row; the character is not replaced.

### Numbers

- A numeric column becomes a fixed-point `integer` column when its number format
   shows a fixed number of decimals *n* (at most 15) and every value fits. A
   value fits if its shortest decimal form, the shortest decimal string that
   converts back to the same binary64 value, has at most *n* fractional digits,
   and the stored value lies within ±(2^53−1). `scale` is 10^*n*. The stored
   value is that decimal string with the decimal point moved *n* places,
   computed on the digits, not in binary floating point: 19.99 with *n* = 2 is
   stored as 1999, although 19.99 × 100 is 1998.9999999999998 in binary64.
- A currency becomes the `unit` (ISO 4217 code) only when the source names
   it unambiguously: an ODS currency cell (`office:currency`), an ISO code
   in the number format (`[$EUR]`, `"EUR"`), or the symbol `€`. Other
   symbols, such as `$`, are reported and set no unit.
- A percent format with *n* decimals shows the value × 100. Its column is a
   ratio with `scale` 100 × 10^*n*, and a value fits if its shortest decimal
   form has at most *n* + 2 fractional digits: 0.2535 in format `0.00%` is
   stored as 2535 with `scale` 10000. Because `scale` is at most 10^15,
   *n* is at most 13 here.
- The number format is kept as `display`.
- A numeric column that does not meet these conditions becomes `number` and
   is reported, so a person can decide on a scale. Values are never rounded
   to fit a scale, with one exception: the cached results of a column
   formula that rounds to the decimals of the number format (see
   [Formulas](#formulas)).
- A numeric column holding an integer outside ±(2^53−1) becomes a `string`
   column: every number in it is imported as its shortest decimal string,
   and the column is reported. This is the one case where numbers become
   strings; it does not count as a type conflict.

### Formulas

A column formula is created when every data cell of a column holds the same
formula relative to its row, and that formula uses only `+ - * /`, parentheses,
non-negative numeric literals and references to cells in the same row of the
same worksheet, each within the imported columns. A row in which the formula
cell is empty and every cell the formula refers to is empty, such as a blank row
or a row with a section title, does not count: the column formula leaves its
cell empty ([Evaluation](specification.md#evaluation)). A row in which the
formula cell holds the column formula with the cached result 0 and every cell it
refers to is empty, as left by filling a formula down past the data, does not
count either: the JSSS result of such a row is empty, so its cell becomes empty,
and the column is reported once as
`formula FORMULA on empty rows, imported as empty`.

`ROUND(EXPR,0)/S`, where *S* is the `scale` the column gets, and
`ROUND(EXPR,0)` for a column without scale, are read as `EXPR`, because the
JSSS result is rounded the same way. These are the shapes that
[Export](#export) writes, so exported column formulas survive a round trip.
No other function is accepted.

XLS files store formulas as token arrays, not as text. Import decodes the
tokens of the subset above: cell references, shared formulas, numbers,
`+ - * /`, signs, parentheses and `ROUND`. A cell with other tokens, such as
an array formula, keeps its cached value, and each column with such cells is
reported once as `formulas not available in XLS, values kept`.

- References become column names. Because spreadsheet formulas compute on
   human values and JSSS formulas on stored values, scaled columns get
   explicit factors: a reference to a column with `scale` *s* becomes
   `name/s`, and the whole expression is multiplied by the result column's
   `scale`. The converter may simplify the rewritten formula.
- The rewritten formula must reproduce every cached result of the column
   under the JSSS [evaluation rules](specification.md#evaluation). If it
   does not, the column is imported as plain values and the difference is
   reported.
- A column whose cached results do not fit a fixed scale, such as
   16.666666666666668 under the format `#,##0.00`, gets the scale of its number
   format if the rewritten formula reproduces every cached result rounded half
   away from zero to the decimals of that format. The rounding is done on the
   shortest decimal form, as for the scale. The column stores the rounded
   results, 1667 for 16.67, and is reported once as
   `formula FORMULA rounded to N decimals`. The number format shows the
   precision that matters; the longer cached results are rarely needed. If the
   formula does not reproduce them, or refers to another column that could be
   rounded this way, the column becomes `number` with the exact values, as
   above. Other formula columns that refer to a rounded column are checked
   against the rounded values; one that then no longer reproduces its cached
   results keeps its values, as above.
- A cell whose formula differs from the column formula becomes a
   [formula override](specification.md#cell-formula-overrides) if it meets
   the same conditions, and is reported. Otherwise its cached value is
   imported and the lost formula is reported.
- Formulas in columns without a column formula follow the override rule.
- Formulas with functions, ranges, references to other rows or worksheets,
   parentheses or signs nested more than 64 levels deep, or non-numeric
   results keep their cached values and are reported.

### Column Widths

Each column of a typed worksheet gets the `width` that the source gives it: the
width of the column itself (XLSX `<col>`, XLS `COLINFO`, the ODS column style),
otherwise the default width of the worksheet (XLSX `defaultColWidth`, XLS
`STANDARDWIDTH`). A column without either gets no `width`. XLS widths are stored
in 1/256 of the unit, ODS widths as lengths; an ODS length is converted at
12.975 units per inch, the ratio LibreOffice uses with its default font, so ODS
widths are approximate. An approximate width is better than none: a document
exported without widths is hard to read until its widths are set. Every width is
rounded to one decimal, so that XLS and XLSX files of the same worksheet give
the same `width`. A width that the converter cannot read, such as an ODS length
in `px` or an XLSX width written as `1E1`, and a width that is not greater than
0 or above 255 after rounding, is not converted and reported for its column; the
conversion goes on. A headerless worksheet has no column definitions, so its
widths are dropped without a report.

## Export

Export writes one spreadsheet worksheet per JSSS worksheet, in index order,
with the worksheet names from the index.

- Title rows and the column definition row become header rows; a column
   heading shows `title`, or `name` if there is no title. A `title` of `""`
   leaves the heading cell empty.
- `width` becomes the column width. Spreadsheet writers store widths in
   whole pixels of the default font, seven per unit, so a width can change by
   up to 0.1 in a round trip; the next round trip keeps it.
- Values keep their spreadsheet type: numbers stay numbers. A scaled integer
   is written as stored value ÷ `scale`. `display` becomes the cell number
   format.
- `date` and `time` become spreadsheet date and time values.
   `timestamp` becomes a date-time value in the column's `timezone`; the
   time zone itself is not stored in the spreadsheet and is reported once
   per column.
- A column formula becomes a cell formula in every data row, with A1
   references, rewritten from stored to human values so that it yields the
   exported cached value: each reference to a column with `scale` *s* is
   multiplied by *s*, the result is rounded with the spreadsheet `ROUND`
   function to 0 decimals and divided by the result column's `scale`.
   Overrides become the formula of their cell. Cached values are written
   with the formulas. An empty calculated cell stays empty, without a
   formula.
- A `timestamp` column holds seconds, its spreadsheet cells hold days in
   the column's time zone, so a formula referencing a `timestamp` column
   would compute something else in the spreadsheet. Such a column formula or
   override is not exported: its cells get the values only, and the formula
   is reported.
- `ROUND` is left out only when it cannot change the result: no division,
   all scales 1 and every referenced column an integer column.
- XLSX holds formulas of at most 8 192 characters, XLS of at most 1 024.
   These are the documented limits of Excel, not tested with Excel itself. A
   column formula or override whose spreadsheet formula would be longer is
   not exported: its cells get the values only, and the formula is
   reported, as for `timestamp` columns.
- Column formulas and overrides survive an XLSX and an XLS round trip,
   `ROUND` included (see [Formulas](#formulas)).
- Column metadata without a spreadsheet equivalent (`description`,
   `pattern`, `enum`, `unique`, `nullable`, `minimum`, `maximum`, `unit`,
   and `x-` extensions) is not exported; each affected column is reported
   once. So is the column `name` when the heading shows a `title` from which
   import would derive another name.
- Workbook properties other than `format`, `version` and `worksheets`
   (`title`, `description`, extensions), worksheet entry properties other
   than `name` and `file`, and files in the workbook directory other than
   `index.json` and the worksheet files (`README.md`, `AGENTS.md`) are not
   exported and are reported.
- XLSX holds at most 1 048 576 rows and 16 384 columns per worksheet, XLS
   at most 65 536 rows and 256 columns. A cell holds at most 32 767
   characters of text in both. Dates and date-times are written from
   1900-01-01 to 9999-12-31. A larger worksheet, a longer text or a date
   outside that range is an error; nothing is truncated or written as text.

## Not Supported

These spreadsheet features have no JSSS representation. Import reports them
and, where the feature holds a value, keeps the value:

- charts, drawings, images and embedded objects;
- pivot tables, macros and external data connections;
- conditional formatting and visual formatting other than number formats;
- merged cells: the value stays in the top-left cell, the other cells are
   empty;
- comments and notes;
- data validation rules;
- formulas outside the subset described in [Formulas](#formulas).

Visual formatting is reported once per worksheet that has any font, fill,
border or alignment other than the default, not per cell.

## Resource Limits

Spreadsheet files and archives may come from anyone, so reading them is
bounded. A source beyond any of these limits is an error and nothing is
written:

| Limit | Value |
| --- | --- |
| entries in a ZIP container (XLSX, ODS, `.jsss.zip`) | 10 000 |
| inflated size of one entry | 256 MiB |
| inflated size of all entries | 1 GiB |
| XLS file size | 64 MiB |
| ZIP container size (XLSX, ODS, `.jsss.zip`) | 1 GiB |
| characters of cell text and formulas, all worksheets together | 256 Mi |
| characters of one formula | 8 192 |
| non-empty cells and cell losses, all worksheets together | 1 000 000 |
| inflated size of an XML part read as a whole | 32 MiB |
| cells of all worksheets together, empty ones included | 10 000 000 |
| rows per worksheet | 1 048 576 |
| columns per worksheet | 16 384 |
| worksheets | 10 000 |
| XML nodes of one part, element or row read as a whole | 1 000 000 |
| characters of a worksheet name | 255 |
| characters of a number format | 1 024 |
| decimal places of an ODS number format | 99 |
| fonts, and cell formats, of an XLS file | 65 536 each |
| names in a path of a `.jsss.zip` entry, the workbook directory included | 32 |

Inflated sizes are counted while inflating, not taken from the ZIP headers. The
entries of the ZIP central directory are counted before any entry is read; the
count in the end record is not trusted, and a container whose central directory
does not end exactly at its end record is invalid. Worksheets (XLSX), shared
strings (XLSX) and `content.xml` (ODS) are read as a stream, one cell, shared
string or row at a time; other XML parts, such as styles and relationships, are
read as a whole. Elements, attributes and text count as nodes; what is read as a
whole may hold at most the node limit. A cell loss, such as a comment, a merged
range or a formula without cached value, counts as a cell, so a source cannot
produce more losses than cells. A column width record (XLSX `<col>`, XLS
`COLINFO`) and an XLS shared formula count as a cell too, and the shared string
table of an XLSX or XLS file may not hold more entries than the cell limit. An
ODS row may hold at most as many cell elements as a worksheet has columns,
repeated or not. Cells and characters count once per cell they appear in: a
repeated ODS cell, a shared string or a shared formula counts for every cell it
stands for, before it is expanded; empty repeats count nothing. An XLS shared
formula is decoded once per worksheet, so each cell that uses it costs only its
own formula text. The limit that includes empty cells counts every row and
column of a worksheet up to its last non-empty ones, because the import writes
them: a single stray cell far away can exceed it. Delete such cells in the
source. XLS cells are counted while the file is parsed. A repeat count, span or
cell position that is not a positive integer, and a number that is not finite,
make the source invalid, and so do two worksheets with the same name and an XLSX
worksheet part that more than one worksheet uses. XML parts are read without
document type declarations: a part that has one is rejected, and entities and
network access are never used.

The limits bound memory and time, not to a small amount:

- A spreadsheet near the character limit can need more than 2 GiB of memory
   to convert, more for text of non-ASCII characters. So can one with a
   million formula cells, because every loss is kept until the end.
- Conversion time grows with the inflated size, including empty cell
   elements, and with the cells and formulas that repeats expand to: reading
   128 MiB of worksheet XML takes about two minutes, and an ODS file of
   600 bytes with repeated formulas more than one.

### Known Limitations

Some costs arise before a limit applies:

- **XLS:** a malformed OLE container of a few KiB can exhaust memory while
   `OLE::Storage_Lite` reads it.
- **XLSX and ODS:** libxml2 2.9.14 reads an element with very many
   attributes in quadratic time, before its nodes are counted.
- **JSSS sources:** they are validated first, with the costs that the
   specification describes under
   [Untrusted Workbooks](specification.md#untrusted-workbooks).

**Convert files from unknown sources under an operating-system memory limit
and a time limit**, for example 2 GiB and 5 minutes. `-k 10` sends
`SIGKILL` 10 seconds after `SIGTERM`; without it, `timeout` waits for a long
library call to return:

```sh
timeout -k 10 300 prlimit --as=2147483648 -- jsss convert unknown.xls unknown.jsss
```

## Archives

`jsss convert inventory.jsss inventory.jsss.zip` packs a workbook; the reverse
unpacks it. Files are packed and unpacked byte for byte, so an archive round
trip changes nothing. Spreadsheet conversions accept an archive in place of a
workbook directory. Archive layout and the path checks applied before extraction
are defined in the [specification](specification.md#archives).
