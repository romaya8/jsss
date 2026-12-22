# Building and testing

The distribution is built with `Module::Build::SysPath`. Its inputs are
`Build.PL`, `MANIFEST`, `MANIFEST.SKIP`, `LICENSE`, `lib/`, `script/`, `t/`,
`xt/`, `docs/jsss/`, `examples/`, `README.md`, `AGENTS.md` and `Changes`.
`./Build dist` generates `META.yml` and `META.json`. The version comes from
`lib/Spreadsheet/JSSS.pm`.

Run source tests, distribution tests and build the archive with:

```sh
prove -lr t
perl Build.PL
./Build disttest
./Build dist
```

`./Build distdir` copies the files read-only. Tests that copy fixtures must
be able to delete those copies, for example with
`remove_tree({safe => 0})`.

From a checkout or an unpacked archive, test and install with:

```sh
perl Build.PL
./Build
./Build test
./Build install
```

Only files listed in `MANIFEST` are shipped and installed. After adding,
moving or removing a file, update `MANIFEST` (`./Build manifest` adds
missing files that `MANIFEST.SKIP` does not exclude) and rerun
`perl Build.PL`, which warns about files it will not install. In a fresh
checkout it also reports `META.json` and `META.yml` as missing;
`./Build distmeta` or `./Build dist` creates them.

## Installed documentation

`docs/jsss/` installs into the `jsss` subdirectory of the `Sys::Path`
documentation directory, together with the agent skill in
`docs/jsss/skills/jsss/` (its `exams/` are excluded by `MANIFEST.SKIP`).
`Spreadsheet::JSSS::SPc` holds the paths: in a checkout `docdir` is
`docs/`, and `./Build install` rewrites the installed copy with the
literal `Sys::Path` paths. `Spreadsheet::JSSS->docdir` and `jsss docdir`
append `jsss`.

Check an install without writing to the system:

```sh
./Build install --destdir=/tmp/stage
```

The staged tree holds the documents under the `Sys::Path` documentation
directory and an `SPc.pm` with literal paths. The documentation directory
comes from the `Sys::Path` build (`--sp-docdir`, `--sp-prefix`), not from
`--install_base` or `--install_path`.

A Debian package must keep the documents readable for `jsss docdir` and the
agent skill: `dh_compress` compresses larger files in `/usr/share/doc`, so
exclude them with `dh_compress -X.md`. Systems that drop `/usr/share/doc`,
such as minimal container images, have no installed documentation; the
commands other than `docdir` do not need it.

Use `perl -Ilib script/jsss` when exercising source changes; an installed
`jsss` may load an earlier library version.

## Releasing

Only `lib/Spreadsheet/JSSS.pm` carries a `$VERSION`; the other modules
have none. To release:

1. Set `$VERSION` in `lib/Spreadsheet/JSSS.pm`.
1. Head the newest `Changes` entry with that version and the release date.
1. Run `prove -lr t`, then `perl Build.PL`, `./Build disttest` and
   `./Build dist`.
1. Run `prove -lr xt`; `xt/author/distmeta.t` checks the new `META.yml`
   and the repository and bug tracker links in `META.json`.
1. Check that every prerequisite `Build.PL` requires with a minimum
   version is released on CPAN in that version; a version installed only
   locally passes every test here and fails for CPAN users.
1. Rebuild the archive with `./Build dist` if any file changed since the
   last build.
1. Inspect the archive with `tar tzf Spreadsheet-JSSS-VERSION.tar.gz` and a
   staged `./Build install --destdir=DIR`.
1. Upload the archive to PAUSE.

## Tests

Name tests `t/NN_TEXT.t`, using 00–99 and underscores. `00` covers module
loading and command smoke tests.

Behavior tests are fixture-driven with `Test::Dirs`. A case is an input
workbook directory plus the expected output under `t/fixtures/`. Create a new
case from the intended behavior and see it fail before implementing it.

`FIXIT=1` regenerates the expectations. Review them against the intended
behavior, not against the new output:

```sh
FIXIT=1 prove -l t/NN_TEXT.t
git diff -- t/fixtures/
prove -l t/NN_TEXT.t
```

The last run, without `FIXIT`, confirms that the checked-in expectations
pass.

The case layout, the transcript format and the checks of `recalc` cases are
described in [fixtures](fixtures.md).

Author tests in `xt/` are not run by `./Build test`. Run them from the
checkout; `xt/author/distmeta.t` needs the `META.yml` of `./Build dist` and
skips without it:

```sh
prove -lr xt
```

`xt/author/libreoffice.t` checks that LibreOffice recalculates exported XLSX
and XLS formulas to the cached values written with them. It needs `soffice`
and is skipped without it.

## Conversion formats

Each conversion format is one Moose class in
`lib/Spreadsheet/JSSS/Format/`, extending `Spreadsheet::JSSS::Format` and
consuming the roles of what it can do: `Format::Role::Reader`,
`Format::Role::Writer`, `Format::Role::Workbook` for the JSSS side, and
`Format::Role::Package` for ZIP containers and XML parts. The class declares
its `suffix`; the registry in `Spreadsheet::JSSS::Format` finds the classes
with `Module::Pluggable`.

- **Dropping a format:** delete its class file and its tests and fixtures.
   Nothing else refers to it; `t/08_formats.t` checks this for XLSX, XLS and
   ODS.
- **Adding a format:** add the class and a fixture group with sources made by
   a generator script.

A source file is untrusted input. Every quantity a reader takes from it, such as
a count, a span, a repeat, a nesting depth, a list of parts or styles, or the
size of text or an XML element, is bounded by a limit of
`Spreadsheet::JSSS::Format` (`max_*` attributes, `count_cells`, `count_text`,
`check_*`) before the reader allocates or loops over it. A new limit gets a test
with a source just beyond it. Time counts as well as memory: a lookup or path
resolution that is quadratic in the input is as much a defect as an unbounded
allocation. Work per cell counts too: a structure that many cells refer to, such
as an XLS shared formula, is decoded once per worksheet, so that each cell costs
only its own result, which `count_text` counts. The user-visible limits are
listed in "Resource Limits" in [conversion](conversion.md#resource-limits). XML
parts are read with `Format::Role::Package` (`xml_part`, `copy_element`), which
counts nodes.

A third-party parser does its own work before these limits apply. Give it only
the input the reader needs: the XLS reader passes Spreadsheet::ParseExcel an
allowlist of records (`_handlers` in `Format/XLS.pm`), because many of its other
handlers expand a range or a count from the file. Cost that remains inside a
parser belongs in "Known Limitations" in
[conversion](conversion.md#known-limitations).

The registry searches only the library directory that holds
`Spreadsheet/JSSS/Format.pm`, so a `Format::*` module in another `@INC`
directory is never loaded. This needs `Module::Pluggable` 6.4, the tested
version with `search_dirs_strict`.

Source spreadsheets of the fixtures are made by the scripts in
`dev/convert-sources/`, which is not part of the distribution. `ods.pl`
converts with `soffice` and a temporary profile. Archive::Zip 1.68 writes a
symbolic-link member by creating a link on disk named after the output
handle and leaves the member's data out, so `archive.pl` writes such members
as files and patches their attributes. `xlsx.pl` pins the creation time
of each workbook, so a rerun reproduces the committed sources byte for byte.
Excel::Writer::XLSX writes cached formula values with 15 significant digits
(`0.833333333333333`); expectations of its sources use those values, not
Perl's shortest form.

## Formulas

Workbook formulas are evaluated through `Data::Formula`, never with Perl
`eval`. A workbook is untrusted input, and the specification defines the
arithmetic exactly (binary64 operations, one final rounding half away from
zero), which an `eval` of the formula text would not guarantee.

## Patterns

Column patterns are matched with RE2 through `re::engine::RE2`, never with
Perl's backtracking engine. A crafted pattern such as
`^a*a*a*a*a*a*a*a*a*a*$` takes Perl seconds on a 31-character value, while
RE2 matches in time linear in the value. `Spreadsheet::JSSS::Pattern`
compiles with `-strict`, so a pattern RE2 cannot compile is reported as
invalid instead of silently falling back to Perl. RE2 rejects a compiled
program above its 8 MiB memory limit as `pattern too large`; at the
default limit, about 700 `{1000}` quantifiers reach it.

RE2 is linear in the value for a fixed pattern, but its cost per character
grows with the compiled size of the pattern. For an unanchored pattern of
200 `{1000}` quantifiers, an 80 000-character value takes about 20 s;
anchored patterns fail fast. RE2 works in UTF-8 mode only for a pattern
stored as UTF-8 and reads a value stored as Latin-1 byte by byte, so
`compile` upgrades the pattern and `match` upgrades a copy of the value;
match values through `match`, not with `=~`.

## Documentation checks

Check and tidy Markdown with `mdtidy`:

```sh
docs="README.md AGENTS.md docs/jsss/*.md docs/jsss/skills/jsss/*.md examples/inventory.jsss/*.md"
mdtidy --inplace $docs
git diff
mdtidy $docs
```

Check POD with `podchecker`:

```sh
podchecker $(find lib -name '*.pm') script/jsss
```

The format specification in `docs/jsss/specification.md` is the source of truth
for format behavior and does not depend on the Perl implementation. Change
the specification first, then the code.
