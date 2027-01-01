# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The voice channel row is pressed where it is at that moment, and never twice."""

import unittest
from unittest import mock

import e2e_channel_row
import e2e_voice_activity

HOME = "http://app/#/channels"
VOICE = "http://app/#/channels/lounge"
DM = "http://app/#/channels/dm"


class _Client:
    """A press on the row moves to `pressed`, a (address, labels) pair.

    A pointer tap at the position `nodes` reported lands on a direct message: the rail has moved by then.
    """
    name = "quiet"

    def __init__(self, pressed=(VOICE, ["Leave call"]), start=(HOME, ()), rows_after=0):
        self.pressed = pressed
        self.page = start
        self.rows_after = rows_after
        self.presses = 0

    def nodes(self):
        return [{"t": "lounge", "x": 40, "y": 214}]

    def tap(self, x, y):
        self.page = (DM, ())

    def ev(self, expr):
        if expr == "location.href":
            return self.page[0]
        if self.rows_after:
            self.rows_after -= 1
            return False
        self.presses += 1
        self.page = self.pressed
        return True

    def find(self, label, exact=False):
        return next((t for t in self.page[1] if label.lower() in t.lower()), None)

    def settle(self, _seconds):
        pass

    def shot(self, _name):
        pass

    def wait_for(self, label):
        assert self.find(label), label


class ClickIntoCallTest(unittest.TestCase):
    def setUp(self):
        now = [0.0]

        def sleep(seconds):
            now[0] += seconds

        for target, fake in (("sleep", sleep), ("time", lambda: now[0])):
            patcher = mock.patch.object(e2e_channel_row.time, target, fake)
            patcher.start()
            self.addCleanup(patcher.stop)

    def click(self, client):
        e2e_channel_row.click_into_call(client, "lounge")
        return client.presses

    def test_a_rail_that_moved_since_it_was_read_still_presses_the_channel(self):
        client = _Client()
        self.click(client)
        self.assertEqual(client.page[0], VOICE)

    def test_a_row_not_drawn_yet_is_waited_for_and_pressed_once(self):
        self.assertEqual(self.click(_Client(rows_after=3)), 1)

    def test_a_connecting_screen_counts(self):
        self.assertEqual(self.click(_Client((VOICE, ["Connecting", "Cancel"]))), 1)

    def test_a_new_address_alone_is_not_a_call_and_is_not_pressed_again(self):
        client = _Client((DM, ()))
        with self.assertRaisesRegex(AssertionError, "no call showed.*#/channels/dm"):
            self.click(client)
        self.assertEqual(client.presses, 1)

    def test_the_rails_connection_bar_is_not_a_call(self):
        client = _Client((HOME, ["Connecting"]))
        with self.assertRaisesRegex(AssertionError, "no call showed"):
            self.click(client)
        self.assertEqual(client.presses, 1)

    def test_a_page_already_in_a_call_is_pressed_once(self):
        self.assertEqual(self.click(_Client(start=(VOICE, ["Leave call"]))), 1)

    def test_the_quiet_voice_join_uses_the_same_press(self):
        client = _Client()
        e2e_voice_activity._join(client)
        self.assertEqual(client.presses, 1)


if __name__ == "__main__":
    unittest.main()
