# JSON Spreadsheet (JSSS) Format Specification

Version 0.2. This document is the complete definition of the JSSS format. It
does not depend on any particular implementation; the Perl distribution
`Spreadsheet::JSSS` is one implementation of it.

## Overview

A JSSS workbook is a directory whose name ends in `.jsss`. It contains an
`index.json` that lists the worksheets in order, and one JSON Lines file per
worksheet. Every physical line of a worksheet file is one spreadsheet row,
stored as a JSON array.

```text
inventory.jsss/
├── index.json        workbook metadata and ordered worksheet list
├── README.md         optional: human-readable description
├── AGENTS.md         optional: instructions for AI agents
└── products.jsonl    one worksheet, one row per line
```

A worksheet usually starts with one header row that defines its columns:
name, type, unit, scale, constraints, description and, for calculated
columns, a formula. Data rows follow. Calculated columns store their current
results, so a reader never evaluates formulas; a writer runs a recalculation
after changing inputs.

The format has three layers:

- Schema and semantics: what the data means (header row).
- Data and calculated values: what the data contains (data rows).
- Presentation: how humans see it (`display` formats, applied only by tools
   that render or export).

The key words MUST, MUST NOT, SHOULD and MAY are used as described in
RFC 2119. Validators report every violation of a MUST as an error and every
other reported condition as a warning; see [Validation](#validation).

## JSON Text

Every JSON text of a workbook, `index.json` and each line of a worksheet
file, MUST be an I-JSON message (RFC 7493):

- UTF-8 without byte order mark;
- no object with two members of the same name;
- no surrogate or noncharacter code point in a string or member name,
   whether written literally or as a `\u` escape (`"\ud800"` is invalid);
- no number whose magnitude exceeds the IEEE 754 binary64 range (`1e400`).
   I-JSON only recommends this; JSSS requires it.

Numbers are read as binary64. Rules that depend on exact digits are checked
on the JSON text: `9007199254740993` is outside the `integer` range,
although binary64 reads it as 9007199254740992.

## Workbook

A workbook is a directory whose name ends in `.jsss`. It MUST contain a file
`index.json`. Worksheet files are listed in that index; other files are
allowed. A `.jsonl` file in the workbook directory that the index does not
list is reported as a warning, because it is usually a forgotten worksheet.

`README.md` SHOULD describe the workbook for humans and agents: purpose,
contents of each worksheet, origin of the data, relationships between
worksheets. `AGENTS.md` SHOULD state that the directory is a JSSS workbook
and that agents read and modify it with JSSS-aware tools. Both files are
free-form and are not validated. Column-specific meaning belongs in the
column definitions, not in these files.

### index.json

`index.json` holds one JSON object.

Properties of the index object:

- `format` (required): the string `"JSSS"`.
- `version` (required): the format version as a string `"MAJOR.MINOR"`,
   two decimal integers without leading zeros
   (`^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$`); `"0.2"` for this specification.
- `worksheets` (required): a non-empty array of worksheet entries, in
   display order.
- `title`: the title of the workbook, a string.
- `description`: a short description of the workbook, a string.

Properties of a worksheet entry:

- `name` (required): a non-empty string, unique within the workbook.
- `file` (required): the worksheet file, ending in `.jsonl`, unique within
   the workbook.
- `description`: a short description of the worksheet, a string.

`file` is a plain file name: it MUST NOT contain `/`, `\` or control
characters (U+0000 to U+001F and U+007F), MUST NOT be `.` or `..`, and MUST
NOT start with `.`. Worksheets live directly in the workbook directory.

Example:

```json
{
  "format": "JSSS",
  "version": "0.2",
  "title": "Product inventory",
  "worksheets": [
    {"name": "Products", "file": "products.jsonl"},
    {"name": "Suppliers", "file": "suppliers.jsonl"}
  ]
}
```

The index is the only file a reader needs to find and order the worksheets.
Its formatting is free; tools that rewrite it SHOULD keep the existing
formatting.

## Worksheet File

A worksheet file is UTF-8 encoded JSON Lines:

- No byte order mark. Lines end with LF (U+000A); CR is not allowed as a
   line terminator. The last line ends with LF.
- Every line is exactly one JSON array. Blank lines, lines with other JSON
   values, and JSON values spanning several lines are errors. Line breaks
   inside strings are written as the escape `\n`.
- An empty file is a worksheet without rows.

Line numbers start at 1 and are the spreadsheet row numbers, header rows
included. Columns are numbered from the left and addressed by letters as in
spreadsheet applications: `A` to `Z`, then `AA`, `AB`, … Typed worksheets
also address columns by name.

### Header Rows

A row is a header row if its first cell is a JSON object with a `heading`
property. `heading` MUST be a positive integer written as an `integer`
(`1`, not `1.0`); any other value is an error.

- The row with `"heading":1` is the column definition row. Its cells are
   column definitions, one object per column, in column order. A worksheet
   has at most one column definition row; a worksheet with one is a typed
   worksheet.
- Rows with `heading` 2 or greater are title rows. They carry display titles
   only, for example group titles above the column titles. Each cell is
   `null` or an object with an optional string `title`; the first cell also
   carries `heading`. A title row MAY be shorter than the number of columns,
   but MUST NOT be longer.
   Title rows have no meaning for validation or formulas.
- All header rows come first. Title rows MUST precede the column definition
   row; a header row after the first data row, or a title row without a
   column definition row, is an error.

The heading level marks the row type explicitly, so a reader recognizes the
header from the first cell of the first lines, without consulting
`index.json`.

```jsonl
[{"heading":2,"title":"Article"},null,{"title":"Amounts"}]
[{"heading":1,"name":"product","type":"string"},{"name":"price","type":"integer","unit":"EUR","scale":100},{"name":"quantity","type":"integer"}]
["Battery",12999,2]
```

### Data Rows

- A data row is a JSON array of cells. Each cell is a JSON string, number,
   `true`, `false`, `null`, or a [formula override](#cell-formula-overrides)
   object. Arrays and other objects are errors.
- `null` is an empty cell. Missing trailing cells are empty cells:
   `["Battery"]` and `["Battery",null,null]` are equal in a three-column
   worksheet.
- `[]` is a blank row. It separates groups of rows and has no cells: it is
   exempt from `nullable`, `unique` and formula checks, and recalculation
   leaves it as `[]`. A row of `null` cells is not blank; it is checked like
   any other row.
- In a typed worksheet a data row MUST NOT have more cells than the worksheet
   has columns.

Rows have no identifiers. Inserting or deleting a line changes the row
numbers of the lines after it and nothing else, because formulas only refer
to cells of the same row. Key columns are marked with `unique`.

### Headerless Worksheets

A worksheet whose first line is not a header row is headerless. Its rows may
have any length, its cells MUST be strings, numbers, booleans or `null`, and
it has no types, constraints or formulas. Columns are addressed by letter
only.

## Column Definitions

Each cell of the column definition row is a JSON object that defines one
column. The first one also carries `"heading":1`.

Properties for every type:

- `name` (required): the column identifier.
- `type` (required): the storage type, see [Data Types](#data-types).
- `title`: a human-readable column title.
- `description`: meaning and rules in natural language.
- `nullable`: `false` forbids empty cells. Default `true`.
- `unique`: `true` forbids repeated non-empty values in the column. Default
   `false`.
- `display`: the presentation format for humans and exports.
- `width`: the presentation width of the column for exports.

Properties for some types only:

| Property | Types | Meaning |
| --- | --- | --- |
| `enum` | `string`, `integer`, `number` | array of allowed values |
| `pattern` | `string` | [regular expression](#patterns) to match |
| `minimum` | `integer`, `number`, `timestamp` | smallest stored value |
| `maximum` | `integer`, `number`, `timestamp` | largest stored value |
| `scale` | `integer` | [fixed-point](#fixed-point-numbers) factor |
| `unit` | `integer`, `number` | unit of the human value |
| `timezone` | `timestamp` | IANA time zone; default `UTC` |
| `formula` | `integer` | [column formula](#formulas) |

Rules:

- `name` MUST match `^[a-z_][a-z0-9_]*$` and be unique within the worksheet.
   Lowercase names cannot be confused with column letters and can be used
   in formulas unchanged.
- A property used with a type it does not apply to is an error.
- `minimum` and `maximum` are inclusive. `minimum`, `maximum` and `enum`
   values use the stored representation (euro cents, not euros) and MUST
   themselves be valid values of the column type. `enum` MUST NOT be
   empty, and `minimum` MUST NOT be greater than `maximum`.
- `scale` defaults to 1. `unit` names the unit of the human value, for
   example `EUR`, `kg` or `s`.
- Constraints apply to non-empty cells only; `nullable` governs empty cells.
- `enum` and `unique` compare stored values: strings by their code points,
   without Unicode normalization; `integer`, `number` and `timestamp`
   values numerically, so `1.0` and `1` are equal in a `number` column;
   booleans by value.
- `description` is the place for rules a validator cannot check, such as
   "Postal code. Preserve leading zeros." Writers, including agents, follow
   it when they enter or change values.
- `display` is a spreadsheet number format code as used by spreadsheet
   applications (`#,##0.00 €`, `0.0%`, `DD.MM.YYYY`). Validators only check
   that it is a string. It never changes stored values.
- `width` is the column width in the unit of spreadsheet files: multiples
   of the width of the digit `0` in the default font, cell padding included,
   as Office Open XML stores it (`<col width>`). It is a number greater than
   0 and at most 255. Like `display`, it never changes stored values.
- `timezone` is checked only for its syntax: `UTC` or an IANA zone name such as
   `Europe/Vienna` or `EST5EDT` (`^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$`).
   Whether the zone exists depends on the time zone database of the reader.

### Unknown Properties

Unknown properties in `index.json`, worksheet entries, column definitions,
title cells and override objects are warnings, because they are usually
typos (`nulable`). Properties whose names start with `x-` are extensions and
are never reported.

## Data Types

| Type | JSON value | Example |
| --- | --- | --- |
| `string` | string | `"0815"` |
| `integer` | number written as an integer | `12999` |
| `number` | any number | `0.25` |
| `boolean` | `true` or `false` | `true` |
| `date` | string `YYYY-MM-DD` | `"2026-12-04"` |
| `time` | string `HH:MM:SS` | `"14:30:00"` |
| `timestamp` | integer, seconds since 1970-01-01T00:00:00Z | `1796398200` |

Validation is by JSON value, not by content: in an `integer` column `"12"` is
a string and invalid; in a `string` column `12` is invalid.

- `integer`: the JSON text is an optional `-` followed by digits, without
   fraction or exponent (`5`, not `5.0` or `5e0`). `-0` is invalid. The
   value MUST lie within ±(2^53−1), that is ±9007199254740991, the range in
   which every common JSON implementation represents integers exactly
   (RFC 7493).
- `number`: any JSON number. Implementations read it as IEEE 754 binary64.
   Use `number` only when the source data is floating point; prefer
   `integer` with `scale`. A formula MUST NOT produce a `number`.
- `date`: a valid date in the proleptic Gregorian calendar, from year 0001
   to year 9999. No time zone applies.
- `time`: a time of day from `00:00:00` to `23:59:59`, without fraction or
   time zone.
- `timestamp`: an instant in UTC, as an integer within the `integer` range.
   `timezone` and `display` control presentation only.

Calendar dates and times of day are strings because a date without a time of
day has no instant: storing it as a timestamp would make it change with the
reader's time zone. ISO 8601 strings sort correctly as text.

### Fixed-Point Numbers

An `integer` column with `scale` stores decimal quantities exactly. `scale`
is a power of ten from 1 to 10^15 (`1`, `10`, `100`, …). The human value is
the stored value divided by `scale`:

| Meaning | `unit` | `scale` | Stored | Human value | Shown |
| --- | --- | --- | --- | --- | --- |
| Price | `EUR` | 100 | 12999 | 129.99 | EUR 129.99 |
| Weight | `kg` | 1000 | 1750 | 1.75 | 1.750 kg |
| Length | `m` | 1000 | 1234 | 1.234 | 1.234 m |
| Percentage | | 100 | 25 | 0.25 | 25% |
| Percentage, 2 decimals | | 10000 | 2535 | 0.2535 | 25.35% |
| Permille | | 1000 | 15 | 0.015 | 15‰ |
| Duration | `s` | 1 | 5400 | 5400 | 1h 30min |

The "Shown" column results from `display` formats such as `0%`,
`0.00%` or `#,##0.00 €`.

- `unit` names the unit of the human value. Currencies use ISO 4217 codes;
   other quantities use SI symbols. `unit` is informational: validators do
   not convert units.
- Percentages and permille values are ratios: the human value of 25 % is
   0.25. They have no `unit`; `display` shows them as percent or permille.
   This matches the way spreadsheet applications store percentages.
- Durations are integer seconds with `"unit":"s"`, or another SI time unit
   with `scale` for fractions.
- Converters do not add precision the source did not have. A value that does
   not fit the column's `scale` exactly is a conversion loss, never rounded
   silently.

### Patterns

`pattern` is a regular expression in the syntax of ECMAScript (ECMA-262),
restricted to the subset below. This section fixes its meaning; engines
differ in details such as `$`, `.` and `\d`, so an implementation on another
engine translates the pattern accordingly. The subset consists of:

- literal characters. The characters `\ ^ $ . | ? * + ( ) [ ] { } /`
   MUST be escaped with `\` to match themselves;
- the escapes `\t`, `\n` and `\r` for tab, LF and CR;
- `.`, which matches any character except LF (U+000A), CR (U+000D),
   U+2028 and U+2029;
- `\d` (`[0-9]`), `\D`, `\w` (`[A-Za-z0-9_]`) and `\W`;
- character classes `[…]` and `[^…]` with at least one member. Members
   are characters, the escapes above including `\d`, `\D`, `\w` and
   `\W`, and ranges such as `a-z` between two characters or `\t`, `\n`,
   `\r`, with the first not greater than the second. Inside a class,
   `\ ] [ ^ -` MUST be escaped to match themselves;
- greedy quantifiers `*`, `+`, `?`, `{n}`, `{n,}` and `{n,m}`, with
   n ≤ 1000 and, for `{n,m}`, n ≤ m ≤ 1000, a limit that common engines
   accept; lazy quantifiers such as `*?` are not part of the subset. A
   group quantified with `*`, `+` or `{…}` MUST NOT contain a quantifier,
   because nested repetition can make matching time grow exponentially with
   the length of the value; `?` on such a group is allowed, as in
   `^([A-Z]{2}-)?[0-9]+$`;
- groups `(…)` and `(?:…)`, nested at most 50 deep, and alternation `|`;
- the anchors `^`, which matches only at the start of the value, and `$`,
   which matches only at its end, not before a final line break.

Matching works on Unicode code points and is case-sensitive, as ECMAScript
with the `u` flag and no other flag. `\s` is not part of the subset, because
engines disagree on its characters; list the characters in a class instead,
for example `[ \t]` (written `"[ \\t]"` in JSON).

A value matches if the expression matches anywhere in it, as in JSON Schema;
use `^…$` for a full match. A pattern outside the subset is an error.

The subset has no backreferences or lookaround, so an automaton-based
engine such as RE2 matches in time linear in the length of the value.
Implementations SHOULD use such an engine: on a backtracking engine,
patterns such as `^a*a*a*a*a*a*a*a*a*a*$` or `^(a|a)*$` take polynomial or
exponential time, and a crafted workbook can stall validation. An
implementation MAY reject a pattern whose compiled form exceeds its resource
limits, such as hundreds of `{1000}` quantifiers; it reports such a pattern
as invalid.

```json
{"name":"phone","type":"string","pattern":"^\\+[1-9][0-9]{1,14}$","description":"International telephone number with a plus sign and country code."}
```

## Formulas

A column with `formula` is a calculated column: each of its cells holds the
result of the formula for that row. Readers use the stored value directly.
Writers change the inputs or the formula, then recalculate; they never edit
calculated values by hand.

Defining the formula once per column keeps the business rule in one
reviewable place. A changed rule is a one-line change of the header, not a
change to every cell.

### Syntax

```text
expression = term { ( "+" | "-" ) term }
term       = factor { ( "*" | "/" ) factor }
factor     = { "-" } primary
primary    = name | literal | "(" expression ")"
name       = column name, matching [a-z_][a-z0-9_]*
literal    = digit { digit }
```

- Spaces and tabs between tokens are ignored; inside a name or literal they
   are not allowed.
- `*` and `/` bind tighter than `+` and `-`; operators of the same level
   associate to the left: `a-b-c` is `(a-b)-c`, `a/b*c` is `(a/b)*c`.
- Unary minus binds tighter than `*` and `/`: `-a*b` is `(-a)*b`. It may be
   repeated: `--a` is `a`. There is no unary plus.
- Literals are non-negative decimal integers within the `integer` range.
   There are no decimal literals; write `price*15/100` instead of
   `price*0.15`.
- A name refers to the cell of the named column in the same row. There are no
   references to other rows, other worksheets, cell addresses such as `B2`,
   ranges, or functions.

Positional references would break when a row is inserted, and repeated
references to other rows are what this format moves out of the cells.

### Column Rules

- A calculated column has type `integer`.
- Every name in a formula is a column of the same worksheet with type
   `integer`, `number` or `timestamp`.
- Calculated columns may use other calculated columns. The columns and their
   formula references form a dependency graph that MUST NOT contain a cycle;
   a column referring to itself is a cycle. Each column in a cycle is
   reported.
- Within a row, a calculated column is evaluated after every column it
   refers to, so the result does not depend on column order.

### Evaluation

Formulas operate on stored values: cents, grams, permille units. The formula
author writes scale factors explicitly:

```text
net   = price*quantity                 cents × pieces = cents
vat   = net*vat_permille/1000          cents × permille / 1000 = cents
```

Arithmetic follows these rules, so every implementation computes the same
result:

1. An empty operand cell counts as 0, as in spreadsheet applications. Use
   `"nullable":false` for inputs that must be present.
1. If a formula refers to at least one column and every operand cell it
   refers to is empty, the result is empty and no arithmetic takes place. A
   calculated operand is empty when its result is empty. A column formula
   applies to every row, and a row without values to compute from gets no
   value either. A row that only
   carries a section title, such as `["Blades"]`, thus leaves its calculated
   cells empty. A formula without references always yields a number.
1. Operands and literals are converted to IEEE 754 binary64. Integers in the
   `integer` range convert exactly.
1. Each `+`, `-`, `*`, `/` and unary minus is one binary64 operation with
   round-to-nearest-even, evaluated in the order the syntax defines.
   Implementations MUST NOT reorder or combine operations.
1. Division by zero is an error.
1. Every operand and every intermediate result MUST be finite and lie within
   ±(2^53−1). A value outside this range is an error, even if a later
   operation would bring the result back into range.
1. The final result is rounded once to an integer, half away from zero:
   2.5 becomes 3, −2.5 becomes −3, 2.4999 becomes 2. This is commercial
   rounding and the behavior of the spreadsheet function `ROUND(x;0)`. (The
   default "round half to even" of many `printf` implementations gives 2 for
   2.5 and is not conforming.) A result of −0 is stored as `0`.
1. The rounded result is the cell value. It is checked against the column's
   constraints (`minimum`, `maximum`, `enum`, `unique`) like any other value;
   an empty result is checked against `nullable`.

Example with `price` 12999, `quantity` 2, `vat_permille` 200:
`price*quantity` is 25998; `net*vat_permille/1000` computes 5199600 / 1000 =
5199.6 and stores 5200.

Within the ±(2^53−1) range, `+`, `-` and `*` on integers are exact, so only
division and `number` operands introduce rounding before the final step.

### Cell Formula Overrides

A cell MAY replace the column rule with its own formula:

```json
{"formula":"price*quantity-500","value":25498}
```

- The object requires the properties `formula` and `value`; other
   properties follow [Unknown Properties](#unknown-properties). `formula`
   follows the formula syntax and column rules; `value` is the stored
   result, `null` when the result is empty.
- Overrides are allowed in typed worksheets only, in columns of type
   `integer`, whether calculated or not.
- Other formulas that use this cell see the override's evaluation result,
   which equals `value` when the override is current.
- An override's references join the dependency graph of its row; a cycle
   through an override is an error.
- Every override is reported as a warning, so exceptions never pass review
   unnoticed. A validator MAY offer a strict mode, in which overrides are
   errors.

An override is an exception. A rule that applies to several rows usually
belongs in an additional input column, for example a `discount` column used
by the column formula.

### Stale Values

A calculated cell, or the `value` of an override, is current if it equals its
evaluation result; an empty result is current only as an empty cell or
`"value":null`. Anything else is stale, including an empty cell where the result
is a number, or a value of the wrong type. Validation reports stale values as
errors; recalculation replaces them.

- Stored calculated values are checked only for staleness. Type and
   constraint checks apply to the evaluation result.
- A formula that refers to a calculated cell or an override uses that cell's
   evaluation result, not its stored value. Evaluation therefore never
   depends on stored calculated values, and one recalculation yields the
   final values.
- A cell is not evaluated if one of its operand cells is invalid or cannot
   be evaluated. An operand cell is invalid if it has an error of its own:
   a wrong type, a value out of range, a violated constraint or an empty
   cell in a non-nullable column; for a calculated operand, the same
   applies to its evaluation result. The operand's error or the evaluation
   error is reported; the cell and every cell that depends on it get no
   stale report.

## Canonical Row Serialization

When a tool rewrites a row, it writes the row in the JSON Canonicalization
Scheme (JCS, RFC 8785), followed by LF:

- no whitespace between tokens;
- strings with only the escapes JCS requires: `\"`, `\\`, `\b`, `\f`, `\n`,
   `\r`, `\t` and `\u00XX` (lowercase hex) for other control characters; all
   other characters, including `/` and non-ASCII characters, literally in
   UTF-8;
- numbers as ECMAScript serializes them: integers as plain digits, other
   numbers in the shortest form that converts back to the same binary64
   value;
- object properties sorted, so overrides are written as
   `{"formula":"…","value":…}`.

A rewritten row keeps its number of cells. If a written cell lies beyond its
end, the row is extended with `null` cells up to that cell, and no further.
In a five-column worksheet whose column E is calculated, `["A",1,2]` becomes
`["A",1,2,null,3]`. The unchanged cells of a rewritten row are serialized
canonically too, so `1.50` becomes `1.5`.

A tool that changes some rows MUST leave every other line byte-identical.
Because the serialization is deterministic, a second recalculation writes
nothing.

## Validation

A validator checks a workbook, or one worksheet together with `index.json`,
and reports diagnostics. It never modifies files.

### Diagnostics

Each diagnostic is one line:

```text
FILE[:LINE[:COLUMN]]: SEVERITY: MESSAGE
```

- `FILE` is `index.json` or the worksheet's file name, relative to the
   workbook directory. Problems with the workbook path itself use the path as
   given.
- `LINE` is the line number, `COLUMN` the column letter, each omitted when
   the problem has no such location.
- `SEVERITY` is `error` or `warning`.
- A control character (U+0000 to U+001F, U+007F to U+009F), U+2028 or U+2029
   in any part, for example in a file name, is written as `\u` and four
   lowercase hexadecimal digits, such as `\u000a`, so that a diagnostic stays
   one line.

```text
products.jsonl:42:C: error: expected integer, found string
products.jsonl:57:B: error: value 12 below minimum 100
products.jsonl:81:F: warning: formula override
products.jsonl:1:G: error: formula refers to unknown column 'nett'
```

Locations:

- `index.json` diagnostics have no line or column.
- A problem of a whole worksheet line, such as invalid JSON or a value
   that is not an array, has the line and no column.
- A column definition problem is reported at the column definition row and
   the column. A formula cycle is reported once for each column in the
   cycle, at its definition; a cycle through an override, at the override's
   cell.
- A header row problem is reported at its line, and at the cell if it
   concerns one cell, such as an invalid title.
- A cell problem, including a wrong type or a violated constraint, is
   reported at the cell.
- A row with too many cells is reported at its first extra column.
- A repeated value in a `unique` column is reported at every occurrence
   after the first.
- A stale value or an evaluation error is reported at the calculated cell.
- A `.jsonl` file that the index does not list is reported under its own
   file name, without a line.

Diagnostics are ordered by file: `index.json`, the worksheets in index
order, then unlisted files by name. Within a file they are ordered by line,
then by column position (`Z` before `AA`); a diagnostic without a line
comes first. The order of diagnostics at the same location is not
specified. Message texts are not part of the format; locations, severities
and the conditions below are.

### Conditions

Errors:

- Workbook: the path is missing, not a directory, or its name does not end
   in `.jsss`.
- JSON text: a violation of the [JSON Text](#json-text) rules.
- Index: `index.json` is missing, not valid JSON, or not an object;
   `format` is not `"JSSS"`; `version` is missing, malformed, or has an
   unknown major version; `worksheets` is missing, not an array or empty;
   `title` or `description` is not a string.
- Worksheet entry: a required property is missing or invalid; a name or file
   is duplicated; the file does not exist.
- Worksheet file: invalid UTF-8, byte order mark, CR, missing final LF,
   blank line, or a line that is not a single JSON array.
- Header: a `heading` that is not a positive integer, a header row after
   a data row (a blank row `[]` counts as a data row), a title row without
   a column definition row or longer than the column count, a title cell
   that is neither `null` nor an object, a `title` that is not a string, or
   a second column definition row.
- Column definition: missing `name` or `type`, invalid or duplicate name,
   unknown type, property not applicable to the type, invalid property
   value, or invalid `pattern`.
- Column formula: syntax error, a literal outside the `integer` range,
   unknown column, operand column of a non-numeric type, or a cycle.
- Row: more cells than columns, or a cell that is an array or an object
   other than an override.
- Cell value: wrong JSON type; an `integer` out of range or not written as
   an integer; an invalid date or time; an empty cell in a non-nullable
   column; `pattern`, `minimum`, `maximum`, `enum` or `unique` violated;
   an empty result in a non-nullable column.
- Override: missing or invalid `formula` or `value`, a column type other
   than `integer`, or an override in a headerless worksheet.
- Evaluation: division by zero, or an operand or result out of range or not
   finite.
- Stale value: a calculated value or override value that differs from the
   evaluation result.

Warnings:

- `version` with a newer minor version than the reader supports.
- A `.jsonl` file in the workbook directory that the index does not list.
- An unknown property.
- A formula override. In strict mode, overrides are errors instead.

After an error in the header, a validator still checks rows as far as the
valid column definitions allow.

### Partial Validation

Formulas refer only to the same row of the same worksheet, so validating one
worksheet and `index.json` is complete for that worksheet. Such a run says
nothing about other worksheets and does not report unlisted files. The
worksheet is selected by its `name` in the index; a name the index does not
contain is an error reported for `index.json`.

### Recalculation

Recalculation validates the workbook (or one worksheet), evaluates every
calculated cell and override, and replaces stale values. It writes nothing if
validation reports any error other than stale values, or if any evaluation
fails. Otherwise it rewrites only the rows whose values change, in canonical
serialization, and leaves all other lines byte-identical. Each worksheet file
is replaced atomically (written in full to a new file, then renamed over the
old one); a worksheet without changes is not written.

### Untrusted Workbooks

This format does not bound the size of a worksheet, the length or nesting of
a formula, or the number of calculated columns that build on each other, and
the cost of matching a pattern grows with the product of its expanded size
and the length of the value. A small crafted workbook can therefore need far
more memory or time to validate than its size suggests. Validate workbooks
from unknown sources under an operating-system memory limit and a time limit.

## Versioning

`version` is `MAJOR.MINOR`. A minor version adds features that older readers
can skip, such as new optional properties; a major version changes the
meaning of existing data. A reader rejects a workbook with a major version it
does not know and warns about a newer minor version. Until version 1.0, a new
minor version may also change existing rules.

Changes in version 0.2:

- The column property `width`.
- A formula whose operand cells are all empty yields an empty result (see
   [Evaluation](#evaluation)). In version 0.1, such a formula counts the
   empty operands as 0 and its result is a number; a reader evaluates a
   workbook by the rules of the version in its `index.json`.

## Archives

A workbook is a directory. For transport it MAY be packed into a ZIP archive
named after the workbook with `.zip` appended (`inventory.jsss.zip`). The
archive contains exactly one top-level directory, the workbook directory,
and nothing outside it. The directory name is the archive name without
`.zip`: `inventory.jsss.zip` contains `inventory.jsss/`.

Readers MUST reject an archive with an entry that has an absolute path, a `..`
path component, a drive letter or backslash, a symbolic link, or a path outside
the workbook directory, before extracting anything. A reader MAY reject an
archive whose entry count, path depth or inflated size exceeds its resource
limits; it MUST count inflated bytes while inflating, because the sizes in ZIP
headers are not reliable. An archive is only a transport form; its contents
follow this specification.

## Complete Example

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
[{"heading":1,"name":"sku","type":"string","pattern":"^[A-Z]{3}-[0-9]{4}$","nullable":false,"unique":true,"description":"Stock keeping unit: three letters, dash, four digits."},{"name":"product","type":"string","nullable":false},{"name":"listed","type":"date","display":"DD.MM.YYYY","description":"Date the article was first offered."},{"name":"price","type":"integer","unit":"EUR","scale":100,"display":"#,##0.00 €","minimum":0,"nullable":false,"description":"Unit price excluding VAT, in euro cents."},{"name":"quantity","type":"integer","minimum":0,"description":"Pieces in stock."},{"name":"vat_permille","type":"integer","scale":1000,"display":"0.0%","enum":[0,100,130,200],"nullable":false,"description":"VAT rate as a ratio in permille: 200 is 20 %."},{"name":"net","type":"integer","unit":"EUR","scale":100,"display":"#,##0.00 €","formula":"price*quantity","description":"Stock value excluding VAT."},{"name":"gross","type":"integer","unit":"EUR","scale":100,"display":"#,##0.00 €","formula":"net+net*vat_permille/1000","description":"Stock value including VAT."}]
["BAT-0001","Battery","2026-03-01",12999,2,200,25998,31198]
["CHG-0002","Charger","2026-05-15",7999,3,200,23997,28796]
["CBL-0003","Cable",null,1250,4,200,{"formula":"price*quantity-500","value":4500},5400]
```

- Row 2: `net` = 12999 × 2 = 25998; `gross` = 25998 + 25998 × 200 / 1000 =
   25998 + 5199.6 = 31197.6, stored as 31198.
- Row 3: `gross` = 23997 + 4799.4 = 28796.4, stored as 28796.
- Row 4: `listed` is empty. `net` carries an override (a fixed discount of
   EUR 5.00), reported as a warning; `gross` uses the override's value:
   4500 + 900 = 5400.
