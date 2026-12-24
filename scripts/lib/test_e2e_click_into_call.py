# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A click that missed the voice channel row is made again; one that landed never is."""

import unittest
from unittest import mock

import e2e_channel_row
import e2e_voice_activity

HOME = "http://app/#/channels/general"
VOICE = "http://app/#/channels/lounge"


class _Client:
    """Each tap moves to the next scripted page, a (address, labels) pair."""
    name = "quiet"

    def __init__(self, *pages, start=(HOME, ())):
        self.pages = list(pages)
        self.page = start
        self.taps = 0

    def nodes(self):
        return [{"t": "lounge", "x": 40, "y": 214}]

    def tap(self, x, y):
        self.taps += 1
        if self.pages:
            self.page = self.pages.pop(0)

    def ev(self, _expr):
        return self.page[0]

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
        return client.taps

    def test_a_click_that_hit_nothing_is_made_again(self):
        self.assertEqual(self.click(_Client((HOME, ()), (VOICE, ["Leave call"]))), 2)

    def test_a_click_that_opened_the_channel_is_not_repeated(self):
        self.assertEqual(self.click(_Client((VOICE, ()))), 1)

    def test_a_connecting_screen_counts_without_a_new_address(self):
        self.assertEqual(self.click(_Client((VOICE, ["Connecting", "Cancel"]), start=(VOICE, ()))), 1)

    def test_the_rails_connection_bar_is_not_a_landed_click(self):
        client = _Client((HOME, ["Connecting"]), (VOICE, ["Leave call"]))
        self.assertEqual(self.click(client), 2)

    def test_a_page_already_in_a_call_is_clicked_once(self):
        self.assertEqual(self.click(_Client(start=(VOICE, ["Leave call"]))), 1)

    def test_a_row_that_never_answers_fails_after_a_bounded_number_of_clicks(self):
        client = _Client()
        with self.assertRaisesRegex(AssertionError, "3 times and the call never opened"):
            self.click(client)
        self.assertEqual(client.taps, e2e_channel_row.CALL_CLICKS)

    def test_the_quiet_voice_join_clicks_again_too(self):
        client = _Client((HOME, ()), (VOICE, ["Leave call"]))
        e2e_voice_activity._join(client)
        self.assertEqual(client.taps, 2)


if __name__ == "__main__":
    unittest.main()
