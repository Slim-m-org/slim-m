#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The composite actions' shell reaches shellcheck whole and on its own lines."""

import re
import tempfile
import unittest
from pathlib import Path

import composite_run_blocks as blocks

ROOT = Path(__file__).resolve().parents[2]
ACTIONS = ROOT / ".github" / "actions"

SAMPLE = """\
runs:
  using: composite
  steps:
    - name: block
      shell: "bash -e {0}"
      run: |
        echo "${{ inputs.tag }}"

        if true; then
          echo two
        fi
    - run: echo $one
      shell: bash
    - shell: pwsh
      run: |
        Write-Host hi
    - name: quoted
      shell: bash
      run: '"$HOME/a.sh" "$B"'
"""


class RunBlocks(unittest.TestCase):
    def test_every_bash_block_is_read_and_no_other(self):
        self.assertEqual([line for line, _ in blocks.run_blocks(SAMPLE)], [6, 12, 19])

    def test_a_block_keeps_its_lines(self):
        source = SAMPLE.splitlines()
        for _, script in blocks.run_blocks(SAMPLE):
            for number, line in enumerate(script.splitlines()):
                if "echo two" in line or "fi" == line.strip():
                    self.assertEqual(source[number].strip(), line.strip())

    def test_an_expression_becomes_a_plain_word(self):
        _, script = blocks.run_blocks(SAMPLE)[0]
        self.assertNotIn("${{", script)
        self.assertRegex(script, r'echo "_+"')

    def test_a_single_quoted_command_loses_only_its_yaml_quotes(self):
        self.assertTrue(blocks.run_blocks(SAMPLE)[2][1].endswith('\n"$HOME/a.sh" "$B"\n'))

    def test_a_folded_block_is_refused_rather_than_misread(self):
        with self.assertRaises(ValueError):
            blocks.run_blocks("    - shell: bash\n      run: >-\n        echo hi\n")

    def test_no_bash_step_of_a_real_action_is_missed(self):
        for action in sorted(ACTIONS.glob("*/action.yml")):
            text = action.read_text(encoding="utf-8")
            shells = re.findall(r'^\s+(?:- )?shell: "?bash', text, re.MULTILINE)
            with self.subTest(action.parent.name):
                self.assertEqual(len(blocks.run_blocks(text)), len(shells))

    def test_an_empty_folder_fails(self):
        with tempfile.TemporaryDirectory() as folder:
            self.assertEqual(blocks.main(Path(folder), Path(folder)), 1)


if __name__ == "__main__":
    unittest.main()
