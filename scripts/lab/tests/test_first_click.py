# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The first-click tries, against windows that take the first click, swallow it or do nothing."""
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(HERE), str(HERE / "friend")]

import mac_first_click as first
import mac_input


class Window:
    def __init__(self, takes, stays=True):
        self.takes, self.stays, self.active, self.clicks, self.heard = takes, stays, True, 0, []

    def ask(self, what, quiet=False, **given):
        if what == "stage":
            self.active = given["active"] if self.stays else True
            return self.active
        if what == "native_heard":
            return list(self.heard)
        self.clicks += 1
        if self.takes(self.clicks, self.active):
            self.heard += ["down", "up"]
        self.active = True


class Judged(unittest.TestCase):
    def outcome(self, window, state="inactive"):
        given = {"state": state, "move": True, "hold": 50, "try": 1}
        with mock.patch.object(first, "time", mock.Mock(monotonic=mock.Mock(side_effect=range(0, 999, 5)), sleep=lambda s: None)):
            return first.native_try(window, given, {"x": 1, "y": 1})["outcome"]

    def test_a_click_that_acts_at_once(self):
        window = Window(lambda n, active: True)
        self.assertEqual((self.outcome(window), window.clicks), ("first", 1))

    def test_a_click_that_only_activates_is_told_apart(self):
        self.assertEqual(self.outcome(Window(lambda n, active: active)), "second")

    def test_a_dead_button(self):
        self.assertEqual(self.outcome(Window(lambda n, active: False)), "never")

    def test_a_window_that_cannot_be_made_inactive_is_not_clicked(self):
        window = Window(lambda n, active: True, stays=False)
        self.assertEqual((self.outcome(window), window.clicks), ("not set up", 0))

    def test_what_an_earlier_try_heard_does_not_count(self):
        window = Window(lambda n, active: False)
        window.heard = ["down", "up"]
        self.assertEqual(self.outcome(window), "never")


class Kinds(unittest.TestCase):
    def test_every_kind_is_tried_as_often_as_asked(self):
        tries = list(first.combos(5))
        self.assertEqual(len(tries), 2 * 2 * len(first.HOLDS) * 5)
        self.assertEqual({t["hold"] for t in tries}, {0, 50, 150})

    def test_the_table_counts_by_state_and_by_kind(self):
        rows = [{"part": "app", "what": "channel row", "state": "inactive", "move": True, "hold": 0, "outcome": o} for o in ("first", "second", "second")]
        self.assertIn("| app | channel row | inactive | 3 | 1 | 2 | 0 | 0 | 0 |", first.table(rows))
        self.assertIn("| app | channel row | inactive | True | 0 | 3 | 1 | 2 | 0 | 0 | 0 |", first.table(rows))


class Pointer(unittest.TestCase):
    def test_a_click_without_a_move_posts_only_down_and_up(self):
        api = mock.Mock()
        mac_input.Hand(api).click(3, 4, hold=0, move=False)
        self.assertEqual([c.args[0] for c in api.pointer.call_args_list], ["down", "up"])


if __name__ == "__main__":
    unittest.main()
