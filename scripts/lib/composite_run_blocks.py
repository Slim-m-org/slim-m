#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Writes every bash `run:` block of the composite actions to its own file.

actionlint shellchecks the `run:` blocks of workflows and never opens a
composite action, so `scripts/check-shellcheck.sh` lints what this writes.
Each block keeps its line numbers, so a finding points into the action.yml.
"""

import re
import sys
from pathlib import Path

RUN = re.compile(r"^(?P<lead>\s*)(?P<dash>- )?run:\s*(?P<value>.*)$")
SHELL = re.compile(r"^\s*(?:- )?shell:\s*(?P<value>.*)$")
STEP = re.compile(r"^\s*- ")
EXPRESSION = re.compile(r"\$\{\{.*?\}\}")
BLOCK_STYLES = {"|", "|-", "|+"}


def _indent(line: str) -> int:
    return len(line) - len(line.lstrip(" "))


def _unquoted(value: str) -> str:
    value = value.strip()
    if len(value) > 1 and value[0] == value[-1] and value[0] in "'\"":
        quote = value[0]
        return value[1:-1].replace("''", "'") if quote == "'" else value[1:-1].replace('\\"', '"')
    return value


def _plain(line: str) -> str:
    """The line with each `${{ }}` turned into a word of the same length, as actionlint does."""
    return EXPRESSION.sub(lambda match: "_" * len(match.group()), line)


def _shell_of(lines: list[str], run_line: int, key_column: int) -> str:
    """The `shell:` of the step whose `run:` is on `run_line`."""

    def own_keys(numbers):
        for number in numbers:
            line = lines[number]
            if not line.strip():
                continue
            column = _indent(line) + (2 if STEP.match(line) else 0)
            if column < key_column:
                return
            if column == key_column:
                yield number, line

    for number, line in own_keys(range(run_line, len(lines))):
        if number != run_line and STEP.match(line):
            break
        if found := SHELL.match(line):
            return _unquoted(found["value"])
    for _, line in own_keys(range(run_line, -1, -1)):
        if found := SHELL.match(line):
            return _unquoted(found["value"])
        if STEP.match(line):
            break
    return ""


def run_blocks(text: str) -> list[tuple[int, str]]:
    """Every bash block as (line of its `run:`, script padded to its own line numbers)."""
    lines = text.splitlines()
    blocks = []
    number = 0
    while number < len(lines):
        found = RUN.match(lines[number])
        if not found:
            number += 1
            continue
        start, value = number, found["value"].strip()
        key_column = len(found["lead"]) + len(found["dash"] or "")
        number += 1
        if value in BLOCK_STYLES:
            body = []
            while number < len(lines) and (not lines[number].strip() or _indent(lines[number]) > key_column):
                body.append(lines[number])
                number += 1
            margin = min((_indent(line) for line in body if line.strip()), default=0)
            script = [""] * (start + 1) + [line[margin:] for line in body]
        elif value.startswith((">", "|")):
            raise ValueError(f"line {start + 1}: block style {value!r} is not read here")
        else:
            script = [""] * start + [_unquoted(value)]
        if _shell_of(lines, start, key_column).split(" ")[0] == "bash":
            blocks.append((start + 1, "\n".join(map(_plain, script)) + "\n"))
    return blocks


def main(actions: Path, target: Path) -> int:
    written = 0
    for action in sorted(actions.glob("*/action.yml")):
        for line, script in run_blocks(action.read_text(encoding="utf-8")):
            (target / f"{action.parent.name}.action.yml.{line}.sh").write_text(script, encoding="utf-8")
            written += 1
    if not written:
        print(f"no run block found under {actions}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(Path(sys.argv[1]), Path(sys.argv[2])))
