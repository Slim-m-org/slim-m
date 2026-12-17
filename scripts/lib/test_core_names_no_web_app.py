# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The server, client and wire schema never name a web app module.

A module's page gets what any other developer's page gets (decision 0149). A
branch on one game's id would be the start of core knowing about games.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FIRST_PARTY = re.compile(r"low[-_ ]?poly", re.IGNORECASE)
# Release notes may say what shipped, and tests may use any name.
EXEMPT = re.compile(r"/whats_new/|/tests?/|/tests\.rs$")
SOURCES = (
    ("crates", "*/src/**/*.rs"),
    ("client", "packages/*/lib/**/*.dart"),
    ("schema", "*.yaml"),
)


def naming(files: dict[str, str]) -> list[str]:
    return sorted(
        name
        for name, text in files.items()
        if not EXEMPT.search(name) and FIRST_PARTY.search(text)
    )


class CoreNamesNoWebAppTest(unittest.TestCase):
    def test_no_core_source_names_a_first_party_web_app(self):
        files = {}
        for top, pattern in SOURCES:
            found = {
                str(p.relative_to(ROOT)): p.read_text()
                for p in (ROOT / top).glob(pattern)
            }
            self.assertTrue(found, f"no sources under {top}")
            files |= found
        self.assertEqual(naming(files), [])

    def test_a_branch_on_one_game_is_caught_and_a_release_note_is_not(self):
        branch = 'if module_id == "low-poly-arena" {}'
        self.assertEqual(naming({"crates/a/src/x.rs": branch}), ["crates/a/src/x.rs"])
        self.assertEqual(naming({"client/packages/app/lib/src/whats_new/a.dart": branch}), [])


if __name__ == "__main__":
    unittest.main()
