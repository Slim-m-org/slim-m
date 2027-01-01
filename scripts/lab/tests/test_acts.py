# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What a founder is asked on the way in, answered as the app asks it."""
import sys
import types
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from slimlab import acts  # noqa: E402


class Founder:
    """A friend in a browser who sees one page after the other, and only what is on the page in front."""

    platform, name, phone = "web", "ann", False

    def __init__(self, *questions):
        self.way = types.SimpleNamespace(url="http://space")
        self.pages = [["Create account"], *questions, ["general"]]
        self.tapped = []

    def ask(self, what, **given):
        pass

    def fill(self, **given):
        pass

    def find_any(self, names, timeout=10):
        return next(n for n in names if any(shown.startswith(n) for shown in self.pages[0]))

    def find(self, name, **given):
        return self.find_any([name])

    def tap(self, name, **given):
        self.find_any([name])
        self.tapped.append(name)
        if name in ("Create account", "Nowhere yet", "Continue"):
            self.pages.pop(0)


PURPOSE = ["Friends. Calls have a soundboard.", "Continue"]


class FoundSpace(unittest.TestCase):
    def test_says_the_group_is_nowhere_yet_before_saying_what_the_space_is_for(self):
        founder = Founder(["Discord. A bot", "Nowhere yet. Start with an empty Space."], PURPOSE)
        acts.found_space(founder, "pass")
        self.assertEqual(founder.tapped, ["Create account", "Nowhere yet", "Friends.", "Continue"])

    def test_goes_straight_to_the_purpose_where_the_server_copies_nothing(self):
        founder = Founder(PURPOSE)
        acts.found_space(founder, "pass")
        self.assertEqual(founder.tapped, ["Create account", "Friends.", "Continue"])


if __name__ == "__main__":
    unittest.main()
