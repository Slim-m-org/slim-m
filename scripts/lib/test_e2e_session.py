# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Which pages keep a cookie session, and the scenarios that skip without one."""
import contextlib
import io
import unittest
from unittest import mock

import e2e_session
import e2e_tabs
import e2e_tabs_delete
from e2e_skip import Skip


class CookieSessionTest(unittest.TestCase):
    def test_https_on_the_servers_own_origin_keeps_one(self):
        self.assertTrue(e2e_session.keeps_a_cookie_session(
            "https://localhost:8443", "https://localhost:8443/"))

    def test_plain_http_keeps_none_even_on_the_same_origin(self):
        self.assertFalse(e2e_session.keeps_a_cookie_session(
            "http://localhost:8095", "http://localhost:8095"))

    def test_another_port_is_another_origin(self):
        self.assertFalse(e2e_session.keeps_a_cookie_session(
            "https://localhost:8356", "https://localhost:8095"))

    def test_another_host_is_another_origin(self):
        self.assertFalse(e2e_session.keeps_a_cookie_session(
            "https://app.example.com", "https://api.example.com"))


class TwoTabScenariosTest(unittest.TestCase):
    def _skips_before_a_browser_opens(self, scenario):
        with mock.patch.object(e2e_session, "register_member") as register, \
                contextlib.redirect_stdout(io.StringIO()) as said, \
                self.assertRaises(Skip):
            scenario("http://localhost:8095", None, None)
        register.assert_not_called()
        self.assertIn("skipped: two tabs", said.getvalue())

    def test_the_rotation_scenario_skips_without_a_cookie_session(self):
        self._skips_before_a_browser_opens(e2e_tabs.two_tabs_survive_rotations)

    def test_the_held_tab_scenario_skips_without_a_cookie_session(self):
        self._skips_before_a_browser_opens(
            e2e_tabs_delete.a_held_tab_does_not_bring_back_a_deleted_message)

    def test_a_cookie_session_lets_them_run(self):
        with contextlib.redirect_stdout(io.StringIO()) as said:
            e2e_session.two_tabs_or_skip("https://localhost:8443", "https://localhost:8443")
        self.assertEqual(said.getvalue(), "")


if __name__ == "__main__":
    unittest.main()
