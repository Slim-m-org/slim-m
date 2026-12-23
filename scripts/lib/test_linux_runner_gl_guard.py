# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The Linux runner's GL context rules, run against real GTK in a private Xvfb and weston.

Closing a pop-out on X11 left the engine's EGL context current on the main thread,
and the next GTK paint then ended the whole app with an X error. So did opening one
from a Flutter task that runs inside a paint; on Wayland that paint showed the wrong
picture.
"""

import unittest

from linux_runner_gtk import LinuxRunnerGtkTestCase

NO_DRIVER = 77


class LinuxRunnerGlGuardTest(LinuxRunnerGtkTestCase):
    def check(self, cases, **display):
        run = self.build("gl_context_guard", ("gtk+-3.0", "epoxy"), also=("draw_destroy_guard",))
        guarded = run(**display)
        if guarded.returncode == NO_DRIVER:
            self.missing("GL driver")
        self.assertEqual(guarded.returncode, 0, guarded.stdout + guarded.stderr)
        for case in cases:
            with self.subTest(without_the_guard=case):
                self.assertNotEqual(run(case, **display).returncode, 0)

    def test_the_engines_context_never_meets_a_gtk_paint_on_x11(self):
        self.check(("between-paints", "in-a-paint"))

    def test_a_paint_keeps_its_context_when_a_view_opens_in_it_on_wayland(self):
        self.check(("in-a-paint",), wayland=self.weston())


if __name__ == "__main__":
    unittest.main()
