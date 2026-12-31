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
    """Fields keep what is typed or pasted; a `dead` keyboard drops typed text only. Our app has a Server page between the sheet and the account page."""

    def __init__(self, dead, stuck=False):
        self.dead, self.stuck, self.text, self.clip, self.pid, self.app, self.path = dead, stuck, "", "", 1, None, None
        self.page, self.clicked = "start", []
        self.questions = types.SimpleNamespace(answer=lambda: None, told=[])

    def click(self, x, y):
        self.text = ""
        self.clicked.append(y)
        if self.page == "start" and y == 60:
            self.page = "sheet"
        elif self.page == "sheet" and y == 90:
            self.page = "server"
        elif self.page == "server" and y == 430 and not self.stuck:
            self.page = "form"

    def words(self):
        name, y = {"server": ("Continue", 420), "form": ("Create account", 530)}.get(self.page, ("Create your account", 200))
        return [{"name": name, "x": 10, "y": y, "w": 200, "h": 20}]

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
        pages = {"start": [("button", "Connect to a Space", 50)], "sheet": [("field", "", 120), ("button", "Continue", 80)],
                 "form": [("field", "", 230), ("text", "Username", 355), ("field", "", 370), ("text", "Password", 425), ("field", "", 440)]}
        forms = [("button", "Continue", 80), ("field", "", 100), ("field", "", 200)]
        found = pages.get(self.page, []) if self.app == "ours" else forms
        return [{"role": role, "name": name, "x": 10, "y": y, "w": 200, "h": 20} for role, name, y in found]

    def do_stop(self, hard=False):
        pass

    def _place(self, x, y):
        pass


def played(dead, stuck=False):
    with tempfile.TemporaryDirectory() as folder, mock.patch.object(mac_signup.time, "sleep"):
        screen = Screen(dead, stuck)
        stage = mac_signup.Stage(screen, None, Path(folder))

        def opened(app, *_):
            screen.page, screen.app = "start", "ours" if app == Path("a") else "form"

        stage.open = opened
        results = mac_signup.play_all(stage, {"ours": Path("a"), "form": Path("b")}, "http://x", Path(folder))
        return results, mac_signup.table(results), screen


class Probe(unittest.TestCase):
    def test_every_subject_and_reader_is_played_and_told(self):
        results, told, screen = played(dead=False)
        self.assertEqual(10, len(results))
        self.assertNotIn("NO", told)
        self.assertNotIn("broke", told)
        self.assertIn("ours on | ours off", told)
        self.assertIn(380, screen.clicked)  # The Username field, not the Server field above it.

    def test_a_server_page_that_stays_is_not_blamed_on_the_keyboard(self):
        results, told, _ = played(dead=False, stuck=True)
        self.assertEqual("page not reached", results["ours", "on"]["click Username, type"]["result"])
        self.assertNotIn("NO", told)

    def test_a_keyboard_that_types_nothing_is_told_apart_from_a_lost_cursor(self):
        _, told, _ = played(dead=True)
        self.assertIn("NO (paste ok)", told)
        self.assertNotIn("| ok |", told)


if __name__ == "__main__":
    unittest.main()
