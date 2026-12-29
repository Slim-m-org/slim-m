# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The Linux runner rounds GTK's window shadow for the splash only, and says
whether the window can be seen through, run against real GTK.

The splash cut round corners while the shadow stayed square, which showed as
bright wedges on the desktop.
"""

import unittest

from linux_runner_gtk import LinuxRunnerGtkTestCase


class LinuxRunnerSplashCornersTest(LinuxRunnerGtkTestCase):
    def test_an_opaque_screen_is_left_square(self):
        # Xvfb without a compositing manager.
        done = self.build("splash_corners")("opaque")
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)

    def test_a_see_through_window_is_marked_until_it_is_hidden(self):
        run = self.build("splash_corners")
        done = run("see-through", wayland=self.weston())
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)

    def test_the_window_is_born_without_a_title_bar(self):
        done = self.build("splash_chrome")(wayland=self.weston())
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)


if __name__ == "__main__":
    unittest.main()
