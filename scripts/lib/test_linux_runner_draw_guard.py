# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The Linux runner never destroys a window inside a draw, run against real GTK in a private Xvfb.

Flutter's engine runs its tasks while a draw waits for a frame. One of them could
close the pop-out being drawn, and the draw then went on with a freed window.
"""

import unittest

from linux_runner_gtk import LinuxRunnerGtkTestCase


class LinuxRunnerDrawGuardTest(LinuxRunnerGtkTestCase):
    def test_a_window_closed_in_a_draw_outlives_the_draw(self):
        run = self.build("draw_destroy_guard")
        guarded = run()
        self.assertEqual(guarded.returncode, 0, guarded.stdout + guarded.stderr)
        unguarded = run("without-the-guard")
        self.assertIn("!gdk_window_is_destroyed(drawn)", unguarded.stdout + unguarded.stderr)


if __name__ == "__main__":
    unittest.main()
