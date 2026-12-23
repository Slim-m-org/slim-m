# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The Linux runner's keyboard focus rules, run against real GTK in a private Xvfb.

After a click in the YouTube panel's webview, no Flutter text field could be
typed in until the window gave the keyboard back to the Flutter view.
"""

import unittest

from linux_runner_gtk import LinuxRunnerGtkTestCase


class LinuxRunnerFocusTest(LinuxRunnerGtkTestCase):
    def test_a_click_in_flutter_takes_the_keyboard_back_from_the_webview(self):
        run = self.build("flutter_view_focus")()
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)


if __name__ == "__main__":
    unittest.main()
