# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The sign-up probe played on a made-up screen, without a Mac."""
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock

from PIL import Image, ImageDraw

LAB = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(LAB))
import mac_signup  # noqa: E402


class Screen:
    """Fields keep what is typed or pasted; a `dead` keyboard drops typed text only."""

    def __init__(self, dead):
        self.dead, self.text, self.clip, self.pid, self.app, self.path = dead, "", "", 1, None, None
        self.questions = types.SimpleNamespace(answer=lambda: None, told=[])

    def click(self, x, y):
        self.text = ""

    def do_type(self, word, delay=0):
        self.text += "" if self.dead else word

    def do_key(self, key):
        if key == "Control+v":
            self.text += self.clip

    def copy(self, text):
        self.clip = text

    def copied(self):
        return self.text

    def field_words(self, fields):
        return []

    def picture(self):
        image = Image.new("RGB", (1280, 800), "white")
        ImageDraw.Draw(image).rectangle((0, 0, 10 * len(self.text), 800), fill="black")
        return image

    def elements(self):
        return [{"role": role, "name": name, "x": 10, "y": y, "w": 200, "h": 20} for role, name, y in
                (("button", "Connect to a Space", 50), ("button", "Continue", 80), ("field", "", 100), ("field", "", 200))]

    def do_stop(self, hard=False):
        pass

    def _place(self, x, y):
        pass


def played(dead):
    with tempfile.TemporaryDirectory() as folder, mock.patch.object(mac_signup.time, "sleep"):
        stage = mac_signup.Stage(Screen(dead), None, Path(folder))
        stage.open = lambda *_: None
        results = mac_signup.play_all(stage, {"ours": Path("a"), "form": Path("b")}, "http://x", Path(folder))
        return results, mac_signup.table(results)


class Probe(unittest.TestCase):
    def test_every_subject_and_reader_is_played_and_told(self):
        results, told = played(dead=False)
        self.assertEqual(10, len(results))
        self.assertNotIn("NO", told)
        self.assertNotIn("broke", told)
        self.assertIn("ours on | ours off", told)

    def test_a_keyboard_that_types_nothing_is_told_apart_from_a_lost_cursor(self):
        _, told = played(dead=True)
        self.assertIn("NO (paste ok)", told)
        self.assertNotIn("| ok |", told)


if __name__ == "__main__":
    unittest.main()
