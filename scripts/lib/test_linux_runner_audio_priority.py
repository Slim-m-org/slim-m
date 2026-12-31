# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The watch that raises the call's audio threads, against a fake realtime portal.

No display is needed. The test brings up its own D-Bus daemon; the desktop's buses are never reached.
"""

import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

from linux_runner_gtk import RUNNER, LinuxRunnerGtkTestCase


class AudioPriorityTest(LinuxRunnerGtkTestCase):
    def test_priority_is_asked_for_only_in_a_call_and_again_after_a_refusal(self):
        for tool in ("g++", "pkg-config", "dbus-daemon"):
            if shutil.which(tool) is None:
                self.missing(tool)
        flags = subprocess.run(["pkg-config", "--cflags", "--libs", "gio-2.0"],
                               capture_output=True, text=True)
        if flags.returncode != 0:
            self.missing("development package of gio-2.0")
        with tempfile.TemporaryDirectory() as scratch:
            binary = Path(scratch) / "audio_thread_priority_test"
            built = subprocess.run(
                ["g++", "-std=c++17", "-Wall", "-Wextra", "-Werror", "-Wno-unused-parameter", "-pthread",
                 "-o", str(binary), str(RUNNER / "test/audio_thread_priority_test.cc"), *flags.stdout.split()],
                capture_output=True, text=True, timeout=180,
            )
            self.assertEqual(built.returncode, 0, built.stderr)
            for scenario in ("idle", "call", "refused-then-allowed", "refused", "new-thread"):
                with self.subTest(scenario):
                    run = subprocess.run([str(binary), scenario], capture_output=True, text=True, timeout=60)
                    self.assertEqual(run.returncode, 0, run.stderr)


if __name__ == "__main__":
    unittest.main()
