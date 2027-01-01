# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What the lab asks of the Mac app's window, tried against an app that behaves and against ones that do not."""
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from slimlab import window_checks  # noqa: E402
from slimlab.friend import FriendError  # noqa: E402
from slimlab.story import untried_first  # noqa: E402

SPLASH_THEN_FULL = [[0.0, []], [0.9, [[360.0, 260.0]]], [2.3, [[1280.0, 720.0]]]]


class App:
    """Stands in for the helper at a Mac app: a window, a process and the close-to-tray choice."""

    def __init__(self, **faults):
        self.faults, self.alive, self.shown, self.tray, self.at = faults, False, False, True, 0.0

    def ask(self, what, **given):
        return getattr(self, what)(**given)

    def start(self, fresh=True):
        self.tray = True if fresh else self.tray
        self.alive = self.shown = True
        self.born = self.at
        return {"window": [0, 31, 1280, 751], "windows since the start": self.faults.get("windows", SPLASH_THEN_FULL)}

    def see(self):
        return [{"role": "button", "name": "Connect to a Space. You run your own.", "x": self.faults.get("button_x", 540), "y": 450, "w": 460, "h": 70}]

    def tap(self, name, role):
        self.shown = False
        self.alive = self.tray and not self.faults.get("red_quits")

    def foreground(self):
        self.shown = self.alive and not self.faults.get("stays_hidden")

    def close_to_tray(self, on):
        self.tray = on or self.faults.get("choice_ignored", False)

    def stop(self):
        stuck = self.faults.get("no_quit")
        self.alive = self.shown = bool(stuck)
        return "stuck" if stuck else "ended"

    def do_alive(self):
        if self.faults.get("ends_after") is not None and self.at - self.born > self.faults["ends_after"]:
            self.alive = False
        return self.alive


class Windows(unittest.TestCase):
    def failed(self, **faults):
        app = App(**faults)
        app.alive_now, app.is_shown = app.do_alive, lambda: app.shown
        ask = lambda what, **given: app.alive_now() if what == "alive" else app.is_shown() if what == "shown" else app.ask(what, **given)
        clock = lambda: app.at
        passing = mock.Mock(monotonic=clock, sleep=lambda s: setattr(app, "at", app.at + s))
        bad = []
        with mock.patch.object(window_checks, "time", passing):
            for title, check in window_checks.CHECKS:
                try:
                    check(ask)
                except FriendError:
                    bad.append(title)
        return bad

    def test_an_app_that_behaves_passes_all(self):
        self.assertEqual([], self.failed())

    def test_each_fault_fails_its_own_check(self):
        titles = [title for title, _ in window_checks.CHECKS]
        for faults, expected in (({"ends_after": 20}, titles[0]), ({"windows": [[0.0, [[1280.0, 720.0]]]]}, titles[1]), ({"button_x": 0}, titles[1]),
                                 ({"red_quits": True}, titles[2]), ({"stays_hidden": True}, titles[2]), ({"choice_ignored": True}, titles[3]), ({"no_quit": True}, titles[4])):
            with self.subTest(faults=faults):
                self.assertEqual([expected], self.failed(**faults))


class Order(unittest.TestCase):
    def test_what_no_earlier_round_reached_goes_first(self):
        plan = [(9, "cut"), (11, "away"), (12, "looks"), (7, "camera")]
        earlier = [[{"number": 9}, {"number": 11}]]
        self.assertEqual([number for number, _ in untried_first(plan, earlier)], [12, 7, 9, 11])
        self.assertEqual(untried_first(plan, []), plan)


if __name__ == "__main__":
    unittest.main()
