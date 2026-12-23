# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The Linux runner's hold on a closed Flutter view, run against real GTK in a private Xvfb.

Closing a pop-out freed the widget Flutter's raster thread was still presenting
into, which ended the whole app.
"""

import unittest

from linux_runner_gtk import LinuxRunnerGtkTestCase


class LinuxRunnerViewGuardTest(LinuxRunnerGtkTestCase):
    def test_a_closed_view_keeps_its_widgets_until_its_present_ends(self):
        run = self.build("view_present_guard")
        guarded = run()
        self.assertEqual(guarded.returncode, 0, guarded.stdout + guarded.stderr)
        unguarded = run("without-the-guard")
        self.assertIn("renderer.count == 0", unguarded.stdout + unguarded.stderr)


if __name__ == "__main__":
    unittest.main()
