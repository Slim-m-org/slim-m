# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The Linux runner answers where its window is by itself, run against real GTK and ATK in a private Xvfb.

A screen reader asking for the position of anything in the app froze it for 25 s:
the question went over D-Bus to the thread that was waiting for the answer.
"""

import unittest

from linux_runner_gtk import LinuxRunnerGtkTestCase


class LinuxRunnerPlugExtentsTest(LinuxRunnerGtkTestCase):
    def test_a_position_is_answered_without_the_bus(self):
        run = self.build("plug_extents_guard")
        guarded = run()
        self.assertEqual(guarded.returncode, 0, guarded.stdout + guarded.stderr)
        unguarded = run("without-the-guard")
        self.assertIn("asked over the bus", unguarded.stdout + unguarded.stderr)


if __name__ == "__main__":
    unittest.main()
