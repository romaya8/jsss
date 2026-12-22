# Agent Instructions

This repository is a Perl distribution built with Module::Build::SysPath
from the hand-maintained `Build.PL`, `MANIFEST` and `MANIFEST.SKIP`. Load the
`perl-module-build-syspath` skill for packaging, installed paths,
distribution testing and release preparation.

`Spreadsheet::JSSS` implements the JSON Spreadsheet (JSSS) format. The format
specification in [docs/jsss/specification.md](docs/jsss/specification.md) is the
source of truth for format behavior and must stand on its own without the
Perl implementation. Change the specification first, then the code.

## Layout

- `lib/Spreadsheet/JSSS.pm`: facade, version source and overview POD.
- `lib/Spreadsheet/JSSS/*.pm`: one module per concern; each owns its API POD.
- `lib/Spreadsheet/JSSS/CLI.pm`: argument parsing and dispatch only. Logic
   belongs in the library.
- `lib/Spreadsheet/JSSS/Format/`: one class per conversion format; deleting
   a format's file must drop only that format. `Format/Role/` holds the
   shared capabilities, `Convert/` the format-neutral mapping.
- `script/jsss`: calls `Spreadsheet::JSSS::CLI` and carries the command POD
   (options, exit codes, examples).
- `lib/Spreadsheet/JSSS/SPc.pm`: install paths; in a checkout `docdir` is
   `docs/`, on install the `Sys::Path` documentation directory.
- `docs/jsss/`: specification, conversion contract, development notes; all
   of it is installed and `jsss docdir` prints its location. Every file
   under `docs/` that `MANIFEST` lists installs into the shared
   documentation directory, so keep documents in `docs/jsss/`.
- `docs/jsss/skills/jsss/`: agent skill for workbook users, installed with
   the documentation; its `exams/` are `teacher` behavioral exams (excluded
   by `MANIFEST.SKIP`). Change `SKILL.md` only after a failing exam; see the
   skill's `README.md`, also for model suitability: Haiku often skips an
   offered skill, so name it in the task.
- `t/lib/`: test helpers; `xt/`: author tests, run by hand (see
   [development](docs/jsss/development.md)).
- `dev/convert-sources/`: generators of the committed fixture
   spreadsheets; not distributed.

## Build and test

Run `prove -lr t` for source tests and `./Build disttest` for distribution
tests; the distribution copy is read-only, so tests must not need write
access to copied fixtures. After adding or moving a file, update `MANIFEST`
and rerun `perl Build.PL`: unlisted files are neither shipped nor
installed. Inspect the `./Build dist` tarball and a
`./Build install --destdir=DIR` tree after packaging changes. Use
`perl -Ilib script/jsss` to exercise source changes; an installed `jsss`
may be older. See [development](docs/jsss/development.md) for build and
install commands.

Validate edited Markdown with `mdtidy --inplace FILE`, review the diff, then
run `mdtidy FILE`. Check POD with `podchecker`.

Name tests `t/NN_TEXT.t`, using 00–99 and underscores. 00 covers load and
command smoke tests.

## Fixtures and FIXIT

Behavior tests are fixture-driven with `Test::Dirs`: each case is an input
directory plus expected output under `t/fixtures/`. Create a new case from the
intended behavior and see it fail before implementing. `FIXIT=1` regenerates
expectations; review `git diff -- t/fixtures/` against the intended behavior,
then rerun without `FIXIT`. Pass the temporary actual-results directory first
and the checked-in expectations second to `is_dir`.
Case files, the transcript format and `recalc` result directories are
described in [fixtures](docs/jsss/fixtures.md); read it before adding a case.

## Rules

- Never evaluate workbook formulas with Perl `eval`.
- Never match workbook patterns with Perl's regex engine. Compile them with
   `Spreadsheet::JSSS::Pattern->compile` (RE2) and match with its `match`
   method; see "Patterns" in [development](docs/jsss/development.md).
- Bound every quantity a format reader takes from a source file with a
   `Spreadsheet::JSSS::Format` limit before allocating or looping, and test it
   with a source just beyond the limit; see "Conversion formats" in
   [development](docs/jsss/development.md).
