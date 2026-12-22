# Agent Instructions

This directory is a JSSS workbook (JSON Spreadsheet): `index.json` lists the
worksheets, and each `.jsonl` file holds one worksheet, one row per line.
Use the `jsss` agent skill, if available, to read or modify it.

- Read values directly; calculated columns store their results.
- Change input cells only. Never edit `net` or `gross` by hand; run
   `jsss recalc` after changing inputs, then `jsss validate`.
- Follow the `description` of each column in the column definition row.
- Keep one row per line and leave unrelated lines unchanged.
