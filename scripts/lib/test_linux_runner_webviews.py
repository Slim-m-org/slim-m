# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The Linux runner's webview channels forget a view that GTK destroyed, run against real GTK and Flutter.

Closing the main window destroyed the YouTube player's view under the channel,
and a capture that was already due then drew the freed view as the app quit.
"""

import unittest

from linux_runner_gtk import LinuxRunnerGtkTestCase

SHARED = ("draw_destroy_guard", "flutter_view_focus")


class LinuxRunnerWebviewsTest(LinuxRunnerGtkTestCase):
    def check(self, channel, *sources):
        result = self.build(channel, flutter=True, itself=False, also=(*SHARED, *sources))()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_the_youtube_player_drops_its_view_and_capture_with_the_window(self):
        self.check("youtube_player_channel", *(f"youtube_player_{part}" for part in
                                               ("input", "navigation", "sandbox", "texture")))

    def test_the_web_app_drops_its_view_with_the_window(self):
        self.check("web_app_channel")


if __name__ == "__main__":
    unittest.main()
