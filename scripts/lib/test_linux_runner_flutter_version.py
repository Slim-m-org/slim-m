# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The Linux runner's guards were written against one Flutter engine.

They rely on how its Linux shell is built inside, which an upgrade can change
without any other test noticing. Each header says when its guard can go.
"""

import unittest

from linux_runner_gtk import RUNNER
from test_flutter_version_is_pinned_once import pins

CHECKED = "3.47.0"
GUARDS = (
    "view_present_guard.h", "draw_destroy_guard.h", "gl_context_guard.h",
    "key_order_guard.h", "plug_extents_guard.h",
)


class LinuxRunnerFlutterVersionTest(unittest.TestCase):
    def test_the_guards_were_checked_against_the_pinned_flutter(self):
        pinned = {version for versions in pins().values() for version in versions}
        self.assertEqual(
            pinned, {CHECKED},
            f"Flutter changed: read {', '.join(GUARDS)} in {RUNNER}, check each against the new engine's "
            "shell/platform/linux, drop the ones it no longer needs, then set CHECKED here",
        )

    def test_the_guards_named_here_exist(self):
        for guard in GUARDS:
            self.assertTrue((RUNNER / guard).is_file(), guard)


if __name__ == "__main__":
    unittest.main()
