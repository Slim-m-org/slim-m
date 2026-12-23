# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A press on Watch counts only once a share stopped offering it."""

import contextlib
import io
import unittest
from unittest import mock

import e2e_labels as L
import e2e_voice_ui as ui


class _Client:
    name = "quiet"

    def __init__(self, shares, lost_presses=0):
        self.shares, self.lost, self.presses, self.shots = shares, lost_presses, 0, []

    def nodes(self):
        return [{"t": "Watch Alice's screen", "x": 1, "y": n} for n in range(self.shares)]

    def wait_for(self, label):
        assert self.shares, f"never saw {L.shown(label)}"
        return self.nodes()[0]

    def click(self, _label, settle):
        self.presses += 1
        if self.lost:
            self.lost -= 1
        else:
            self.shares -= 1

    def shot(self, tag):
        self.shots.append(tag)


class WatchStreamsTest(unittest.TestCase):
    def watch(self, client, count):
        with contextlib.redirect_stdout(io.StringIO()) as said:
            ui.watch_streams(client, count)
        return said.getvalue()

    def test_every_share_is_pressed_once(self):
        client = _Client(shares=2)
        self.assertEqual(self.watch(client, 2), "")
        self.assertEqual((client.shares, client.presses), (0, 2))

    def test_a_lost_press_is_said_and_made_again(self):
        client = _Client(shares=2, lost_presses=1)
        self.assertIn("changed nothing", self.watch(client, 2))
        self.assertEqual((client.shares, client.presses), (0, 3))

    def test_a_share_that_arrives_late_is_waited_for(self):
        client = _Client(shares=1)
        with mock.patch.object(ui.time, "sleep", lambda _seconds: setattr(client, "shares", 2)):
            self.assertEqual(self.watch(client, 2), "")
        self.assertEqual((client.shares, client.presses), (0, 2))

    def test_a_button_that_never_works_fails_with_a_picture(self):
        client = _Client(shares=1, lost_presses=9)
        with self.assertRaisesRegex(AssertionError, "after 3 presses"):
            self.watch(client, 1)
        self.assertEqual(client.shots, ["watch-stream-stuck"])


if __name__ == "__main__":
    unittest.main()
