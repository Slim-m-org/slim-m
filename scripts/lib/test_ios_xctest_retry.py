# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""scripts/ios-xctest.sh retries once for a simulator that was not ready or a run that hangs, and for nothing else.

A test that fails must fail the job on the first run; a retry that hid it would turn a flake into a green check.
"""
import os
import stat
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[2] / "scripts" / "ios-xctest.sh"

# FAKE_EXITS is the exit code of each call in turn; "hang" sleeps until killed. FAKE_LINE is printed by the first call.
XCODEBUILD = """\
    #!/bin/sh
    echo xcodebuild >>"$RUNNER_TEMP/calls"
    n=$(grep -c '^xcodebuild$' "$RUNNER_TEMP/calls")
    step=$(echo "$FAKE_EXITS" | cut -d' ' -f"$n")
    for arg in "$@"; do case "$arg" in *.xcresult) echo "$arg" >>"$RUNNER_TEMP/bundles";; esac; done
    echo "call $n"
    [ "$n" = 1 ] && [ -n "$FAKE_LINE" ] && printf '%s\\n' "$FAKE_LINE"
    [ "$step" = hang ] && exec sleep 60
    exit "$step"
    """
XCRUN = """\
    #!/bin/sh
    echo "xcrun $*" >>"$RUNNER_TEMP/calls"
    """
XCPRETTY = """\
    #!/bin/sh
    cat >/dev/null
    """


class IosXctestRetry(unittest.TestCase):
    def run_script(self, exits: str, limit: str = "600", line: str = ""):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            bin_dir = root / "bin"
            bin_dir.mkdir()
            for name, source in {"xcodebuild": XCODEBUILD, "xcrun": XCRUN, "xcpretty": XCPRETTY}.items():
                tool = bin_dir / name
                tool.write_text(textwrap.dedent(source))
                tool.chmod(tool.stat().st_mode | stat.S_IXUSR)
            products = root / "home/Library/Developer/Xcode/DerivedData/Runner-x/Build/Products"
            products.mkdir(parents=True)
            (products / "Runner.xctestrun").write_text("")
            (root / "temp").mkdir()
            env = {"PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}", "HOME": str(root / "home"),
                   "RUNNER_TEMP": str(root / "temp"), "SIM_UDID": "UDID-1", "FAKE_EXITS": exits, "FAKE_LINE": line,
                   "XCTEST_LIMIT_SECONDS": limit}
            result = subprocess.run(["bash", "-e", str(SCRIPT)], capture_output=True, text=True, env=env,
                                    timeout=60, check=False)
            calls = (root / "temp/calls").read_text().splitlines() if (root / "temp/calls").exists() else []
            bundles = (root / "temp/bundles").read_text().splitlines() if (root / "temp/bundles").exists() else []
            return result, calls, [Path(b).name for b in bundles]

    def test_a_passing_run_runs_once(self):
        result, calls, _ = self.run_script("0")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(calls, ["xcodebuild"])

    def test_an_unusable_destination_boots_again_and_retries_into_a_second_bundle(self):
        result, calls, bundles = self.run_script("70 0")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(calls, ["xcodebuild", "xcrun simctl bootstatus UDID-1 -b", "xcodebuild"])
        self.assertEqual(bundles, ["RunnerTests.xcresult", "RunnerTests-retry.xcresult"])

    def test_a_failing_test_is_not_retried(self):
        result, calls, _ = self.run_script("65 0")
        self.assertEqual(result.returncode, 65, result.stdout + result.stderr)
        self.assertEqual(calls, ["xcodebuild"])

    def test_a_second_unusable_destination_fails_with_its_code(self):
        result, calls, _ = self.run_script("70 70")
        self.assertEqual(result.returncode, 70, result.stdout + result.stderr)
        self.assertEqual(calls.count("xcodebuild"), 2)

    def test_a_hung_run_is_killed_and_retried(self):
        result, calls, _ = self.run_script("hang 0", limit="1")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(calls, ["xcodebuild", "xcrun simctl bootstatus UDID-1 -b", "xcodebuild"])

    def test_a_run_that_hangs_twice_fails(self):
        result, _, _ = self.run_script("hang hang", limit="1")
        self.assertEqual(result.returncode, 124, result.stdout + result.stderr)

    def test_a_failure_before_a_hang_or_a_dead_simulator_is_not_retried(self):
        lines = [
            "Test Case '-[RunnerTests.CallKitTests testX]' failed (0.012 seconds).",
            "/src/CallKitTests.swift:12: error: -[RunnerTests.CallKitTests testX] : XCTAssertTrue failed",
            '✘ Test "ends the call" failed after 0.010 seconds with 1 issue.',
            '\U00100884  Test endsTheCall() recorded an issue at CallKitTests.swift:9:5: Expectation failed',
        ]
        for line in lines:
            for step, code in (("hang", 124), ("70", 70)):
                with self.subTest(line=line, step=step):
                    result, calls, _ = self.run_script(f"{step} 0", limit="1", line=line)
                    self.assertEqual(result.returncode, code, result.stdout + result.stderr)
                    self.assertEqual(calls, ["xcodebuild"])
                    self.assertIn(line, result.stdout)

    def test_a_hang_after_passing_tests_is_retried(self):
        for line in (
            "Test Case '-[RunnerTests.CallKitTests testFailedCall]' passed (0.012 seconds).",
            "Test Case '-[RunnerTests.CallKitTests testFailedCall]' started.",
            '✔ Test "a failed call ends" passed after 0.010 seconds.',
        ):
            with self.subTest(line=line):
                result, calls, _ = self.run_script("hang 0", limit="1", line=line)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(calls.count("xcodebuild"), 2)

    def test_no_simulator_is_shut_down(self):
        self.assertNotIn("shutdown", SCRIPT.read_text())


if __name__ == "__main__":
    unittest.main()
