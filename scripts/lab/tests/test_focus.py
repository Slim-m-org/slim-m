# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What a message box that takes no cursor leaves behind."""
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(HERE), str(HERE / "friend")]

import driver


class Box(driver.Common):
    """A message box that takes a cursor after so many taps, or never."""

    def __init__(self, after):
        super().__init__()
        self.after, self.taps, self.done = after, 0, []

    def elements(self, every=False):
        return [{"role": "field", "name": "Message", "value": "".join(w for w in self.done if w == "hi"), "focused": self.after is not None and self.taps >= self.after}]

    def do_tap(self, **what):
        self.taps += 1
        return {}

    def _until(self, condition, timeout, what):
        if not condition():
            raise driver.NotSeen(what)

    def focus_record(self, why):
        self.done.append(f"record {why}")

    def do_type(self, text, delay=0.02):
        self.done.append(text)


class Focus(unittest.TestCase):
    def test_what_went_wrong_is_kept_before_anything_is_typed(self):
        box = Box(None)
        with self.assertRaises(driver.NotSeen):
            box.do_fill("hi", name="Message")
        self.assertEqual(box.done, ["record no-cursor", "q"])

    def test_a_time_that_went_well_is_kept_too(self):
        box = Box(2)
        self.assertEqual(box.do_fill("hi", name="Message")["taps"], 2)
        self.assertEqual(box.done, ["record worked", "hi"])

    def test_the_record_keeps_no_keys_and_no_values(self):
        script = (HERE / "friend/focus_log.js").read_text()
        for never in ("keydown", "keypress", "beforeinput", ".value", "textContent", "innerText"):
            self.assertNotIn(never, script)


if __name__ == "__main__":
    unittest.main()
