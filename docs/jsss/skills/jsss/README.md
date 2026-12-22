# jsss Agent Skill

The `jsss` skill teaches an AI agent to work with JSSS (JSON Spreadsheet)
workbooks: read values, edit inputs, add rows, import XLSX, XLS and ODS files,
and export XLSX and XLS files. The agent uses the `jsss` command of
`Spreadsheet::JSSS` for validation, recalculation and conversion instead of
reimplementing them. The agent procedure is in [SKILL.md](SKILL.md).

## Install

The skill needs the `jsss` command on `PATH`:

```sh
cpanm Spreadsheet::JSSS
jsss --version
```

With a perl installed in `/usr`, run `cpanm` as root; a `local::lib` is not
enough, because the documentation directory lies outside it.

`cpanm` installs the skill with the documentation in the directory that
`jsss docdir` prints, next to the specification and the conversion document
it points to. Symlink it into your agent's skill directory, for example for
Claude Code:

```sh
ln -s "$(jsss docdir)/skills/jsss" ~/.claude/skills/jsss
```

The symlink follows upgrades. In a source checkout the skill is in
`docs/jsss/skills/jsss/`, and `perl -Ilib script/jsss docdir` prints the
absolute path of the checkout's `docs/jsss`.

A workbook's `AGENTS.md` can point agents to the skill, as
`examples/inventory.jsss/AGENTS.md` in the source distribution does; the
example is not installed.

## Scope

The skill covers reading, editing and conversion with `jsss` and points to
the specification, the conversion document and `jsss help` for details.
Baseline exams without the skill showed two gaps that it closes:

- When `jsss` is missing, the agent reports it instead of writing an XLSX
   file with another library.
- When adding a row, the agent leaves calculated cells to `jsss recalc`
   instead of computing them by hand.

## Model Suitability

Claude Haiku is suitable when it reads the skill. In four runs of the add-row
exam with the skill offered, all results were correct, but only the one run
that read `SKILL.md` left the calculated cells to `jsss recalc`. With small
models, name the skill in the task or in the workbook's `AGENTS.md`.

## Tests

`exams/` holds repeatable behavioral exams in the format of the `teacher`
skill: a `.test.md` task and a `.results.md` grading key per exam, run in
a sandbox copy of `examples/inventory.jsss/`. The exams belong to the
skill and live next to it, as in other skills; they are excluded from the
CPAN tarball and not installed.

## Sources

- [Agent Skills specification](https://agentskills.io/specification):
   `SKILL.md` metadata and size guidance.
- [Miller agent skill](https://miller.readthedocs.io/en/main/agent-skill/):
   a command-line data tool that ships a skill teaching the tool rather
   than a second implementation; the model for this skill's tool-first
   rule.
