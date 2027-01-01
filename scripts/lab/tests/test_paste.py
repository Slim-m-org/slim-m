# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import random
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(HERE), str(HERE / "friend")]

import driver
import mac_paste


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


class Menu(unittest.TestCase):
    def acts_of(self, kind):
        done = []

        class Friend:
            def __init__(self, name):
                self.name, self.phone = name, False
                self.recorder = type("R", (), {"private": Path("/tmp")})

            def __getattr__(self, what):
                return lambda *a, **args: done.append(f"{self.name} {what}") or {}

        stand_in = lambda name: lambda *args, **more: done.append(name) or {}
        kept = {name: getattr(mac_paste.acts, name) for name in ("write", "react", "send_picture", "send")}
        fresh, mac_paste.fresh_page = mac_paste.fresh_page, lambda friend: None
        for name in kept:
            setattr(mac_paste.acts, name, stand_in(name))
        try:
            mac_paste.attempt(kind, Friend("cas"), Friend("dee"), random.Random(1), {})
        finally:
            mac_paste.fresh_page = fresh
            for name, act in kept.items():
                setattr(mac_paste.acts, name, act)
        return done

    def test_a_menu_kind_reacts_and_writes_before_the_picture_comes(self):
        done = self.acts_of("menu-paste")
        self.assertEqual([d for d in done if d in ("write", "react", "send_picture")], ["write", "react", "write", "send_picture"])
        self.assertIn("dee paste_file", done)

    def test_a_plain_kind_opens_no_menu(self):
        self.assertNotIn("react", self.acts_of("paste"))


class Table(unittest.TestCase):
    def test_each_kind_has_its_own_count(self):
        results = [{"kind": "paste", "outcome": "no cursor"}, {"kind": "file", "outcome": "worked", "taps": 2}, {"kind": "none", "outcome": "other"}]
        rows = mac_paste.table(results + [{"kind": "menu-paste", "outcome": "no picture", "covered": "flt-semantics 795x800"}]).split("\n")[2:6]
        self.assertEqual(rows, ["| paste | 1 | 0 | 0 | 0 | 1 | 0 | 0 |", "| file | 1 | 0 | 1 | 1 | 0 | 0 | 0 |", "| none | 1 | 0 | 0 | 0 | 0 | 0 | 1 |", "| menu-paste | 1 | 1 | 0 | 0 | 0 | 1 | 0 |"])

    def test_the_sender_is_counted_apart(self):
        self.assertEqual(mac_paste.outcome("cas: fill: NotSeen: no cursor in x"), "sender: no cursor")
        self.assertEqual(mac_paste.outcome("dee: fill: NotSeen: no cursor in x"), "no cursor")


if __name__ == "__main__":
    unittest.main()
