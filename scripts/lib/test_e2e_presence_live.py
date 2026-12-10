# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A presence scenario that fails midway must hand alice's network back."""
import unittest
from unittest import mock

import e2e_presence_live as live


class _Alice:
    def __init__(self):
        self.network = "online"
        self.steps = []

    def sign_in_again_if_asked(self):
        self.steps.append("signed in again")

    def go_offline(self):
        self.network = "offline"

    def go_online(self):
        self.network = "online"

    def ev(self, expr):
        return None

    def enable_semantics(self):
        pass


class _Watch:
    def __init__(self):
        self.a = _Alice()

    def until(self, *args):
        pass


class _Carol:
    def __init__(self):
        self.steps = []

    def enable_semantics(self):
        pass

    def sign_in_again_if_asked(self):
        self.steps.append("signed in again")

    def ev(self, expr):
        return "home"

    def wait_for(self, *args, **kwargs):
        raise AssertionError("never saw the rejoin prompt")


class AliceComesBack(unittest.TestCase):
    def test_a_missing_rejoin_prompt_does_not_strand_alice_offline(self):
        w = _Watch()
        with mock.patch.object(live.time, "sleep"), self.assertRaises(AssertionError):
            live._while_alice_was_away(w, _Carol())
        self.assertEqual(w.a.network, "online")

    def test_a_failure_while_alice_restarts_clears_the_slow_network(self):
        w = _Watch()
        def slow(client, latency):
            client.network = "slow"

        with mock.patch.object(live, "_slow_network", slow), \
                mock.patch.object(live.time, "sleep"), \
                mock.patch.object(live, "_close", return_value="home"), \
                mock.patch.object(live, "_reopen", side_effect=AssertionError("boom")), \
                self.assertRaises(AssertionError):
            live._while_alice_was_starting(w, _Carol())
        self.assertEqual(w.a.network, "online")


class ComingBackSignsInAgain(unittest.TestCase):
    """Over plain http a reopened or reloaded page lands on sign-in (decision 0141)."""

    def test_a_reopened_app_signs_in_again(self):
        carol = _Carol()
        with mock.patch.object(live.time, "sleep"):
            live._reopen(carol, "home")
        self.assertEqual(carol.steps, ["signed in again"])

    def test_alice_signs_in_again_after_her_reload_and_leaves_the_member_list_as_it_is(self):
        w = _Watch()
        with mock.patch.object(live, "_slow_network"), mock.patch.object(live.time, "sleep"), \
                mock.patch.object(live, "_close", return_value="home"), \
                mock.patch.object(live, "_reopen"):
            live._while_alice_was_starting(w, _Carol())
        self.assertEqual(w.a.steps, ["signed in again"])


if __name__ == "__main__":
    unittest.main()
