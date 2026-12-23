# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Builds a Linux runner test against real GTK and runs it in a private Xvfb or weston.

SLIMM_REQUIRE_GTK_TESTS=1 turns a missing toolchain into a failure, for CI.
"""

import os
import shutil
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

RUNNER = Path(__file__).resolve().parents[2] / "client/packages/app/linux/runner"
ENGINE = RUNNER.parent / "flutter/ephemeral"


class LinuxRunnerGtkTestCase(unittest.TestCase):
    def missing(self, what):
        if os.environ.get("SLIMM_REQUIRE_GTK_TESTS") == "1":
            self.fail(f"{what} is required here")
        self.skipTest(f"no {what} on this machine")

    def build(self, name, packages=("gtk+-3.0",), also=(), itself=True, flutter=False):
        """Compiles test/<name>_test.cc with the runner files in also; returns a function that runs it.

        <name>.cc is compiled with it unless itself is false, for a test that includes it.
        flutter links the engine that the last Linux build of the app left behind.
        """
        for tool in ("g++", "pkg-config", "xvfb-run"):
            if shutil.which(tool) is None:
                self.missing(tool)
        flags = subprocess.run(["pkg-config", "--cflags", "--libs", *packages],
                               capture_output=True, text=True)
        if flags.returncode != 0:
            self.missing(f"development package of {' and '.join(packages)}")
        engine = []
        if flutter:
            if not (ENGINE / "libflutter_linux_gtk.so").is_file():
                self.missing("built Linux app")
            engine = [f"-I{ENGINE}", f"-L{ENGINE}", f"-Wl,-rpath,{ENGINE}", "-lflutter_linux_gtk"]
        sources = (name, *also) if itself else also
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        binary = Path(scratch.name) / f"{name}_test"
        built = subprocess.run(
            ["g++", "-std=c++17", "-Wall", "-Werror", "-Wno-unused-parameter",
             "-o", str(binary), str(RUNNER / f"test/{name}_test.cc"),
             *(str(RUNNER / f"{source}.cc") for source in sources), *engine, *flags.stdout.split()],
            capture_output=True, text=True, timeout=180,
        )
        self.assertEqual(built.returncode, 0, built.stderr)
        # Only the private display server: never the developer's own Wayland or X display.
        env = {k: v for k, v in os.environ.items() if k not in ("DISPLAY", "WAYLAND_DISPLAY")}
        env.update(GDK_BACKEND="x11", LIBGL_ALWAYS_SOFTWARE="1")

        def run(*args, wayland=None):
            if wayland is not None:
                return subprocess.run([str(binary), *args], env={**env, **wayland},
                                      capture_output=True, text=True, timeout=60)
            return subprocess.run(["xvfb-run", "-a", str(binary), *args], env=env,
                                  capture_output=True, text=True, timeout=60)

        return run

    def weston(self):
        """Starts a private weston with no output; returns the environment that points at it."""
        if shutil.which("weston") is None:
            self.missing("weston")
        runtime = tempfile.TemporaryDirectory()
        self.addCleanup(runtime.cleanup)
        env = {k: v for k, v in os.environ.items() if k not in ("DISPLAY", "WAYLAND_DISPLAY")}
        env.update(XDG_RUNTIME_DIR=runtime.name, LIBGL_ALWAYS_SOFTWARE="1")
        server = subprocess.Popen(["weston", "--backend=headless", "--socket=runner-test", "--idle-time=0"],
                                  env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.addCleanup(server.wait)
        self.addCleanup(server.terminate)
        socket = Path(runtime.name) / "runner-test"
        deadline = time.monotonic() + 30
        while not socket.exists():
            self.assertIsNone(server.poll(), "weston ended before it was ready")
            self.assertLess(time.monotonic(), deadline, "weston was not ready in time")
            time.sleep(0.05)
        return {"XDG_RUNTIME_DIR": runtime.name, "WAYLAND_DISPLAY": "runner-test", "GDK_BACKEND": "wayland"}
