# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The Linux runner hands Flutter one key at a time, run against real GTK in a private Xvfb.

Enter right after fast typing overtook the last letters: the message left cut
short and the letters stayed in the field.
"""

import unittest

from linux_runner_gtk import LinuxRunnerGtkTestCase


class LinuxRunnerKeyOrderTest(LinuxRunnerGtkTestCase):
    def test_enter_never_overtakes_the_letters_before_it(self):
        run = self.build("key_order_guard")
        guarded = run()
        self.assertEqual(guarded.returncode, 0, guarded.stdout + guarded.stderr)
        unguarded = run("without-the-guard")
        self.assertIn("fast typing: sent", unguarded.stdout + unguarded.stderr)


if __name__ == "__main__":
    unittest.main()
