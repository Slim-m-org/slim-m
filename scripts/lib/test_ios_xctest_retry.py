# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""scripts/ios-xctest.sh tries once more for a simulator that was not ready or a run that hangs, and for nothing else.

A test that fails must fail the job on the first run; a retry that hid it would turn a flake into a green check.
"""
import os
import re
import stat
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

from test_windows_builds_do_not_run_under_bash import jobs, steps

SCRIPT = Path(__file__).resolve().parents[2] / "scripts" / "ios-xctest.sh"
WORKFLOWS = SCRIPT.parents[1] / ".github" / "workflows"

# FAKE_EXITS is one word per call: an exit code, "hang" (silent until killed) or "slow" (prints for a while, then passes).
XCODEBUILD = """\
    #!/bin/sh
    echo xcodebuild >>"$RUNNER_TEMP/calls"
    n=$(grep -c '^xcodebuild$' "$RUNNER_TEMP/calls")
    step=$(echo "$FAKE_EXITS" | cut -d' ' -f"$n")
    for arg in "$@"; do case "$arg" in *.xcresult) echo "$arg" >>"$RUNNER_TEMP/bundles";; esac; done
    echo "call $n"
    [ "$n" = 1 ] && [ -n "$FAKE_LINE" ] && printf '%s\\n' "$FAKE_LINE"
    case "$step" in
      hang) sleep 60 & echo $! >>"$RUNNER_TEMP/children"; wait ;;
      slow) echo "Test Suite 'All tests' started"; for i in 1 2 3 4 5 6; do sleep 0.5; echo "line $i"; done; exit 0 ;;
    esac
    exit "$step"
    """
XCRUN = """\
    #!/bin/sh
    echo "xcrun $*" >>"$RUNNER_TEMP/calls"
    if [ "$2" = "$FAKE_STUCK" ]; then trap '' TERM; echo $$ >>"$RUNNER_TEMP/children"; exec sleep 60; fi
    exit 0
    """
RESET = ["xcrun simctl shutdown UDID-1", "xcrun simctl erase UDID-1", "xcrun simctl bootstatus UDID-1 -b"]
XCPRETTY = """\
    #!/bin/sh
    cat >/dev/null
    """


def _alive(pid: str) -> bool:
    try:
        return Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[0] != "Z"
    except OSError:
        return False


# Limits are whole seconds of the clock, so one of 1 can end after a few milliseconds; the tests use 2.
class IosXctestRetry(unittest.TestCase):
    def run_script(self, exits: str, launch: str = "600", line: str = "", silence: str = "600", whole: str = "900",
                   stuck: str = ""):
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
                   "XCTEST_LAUNCH_SECONDS": launch, "XCTEST_SILENCE_SECONDS": silence,
                   "XCTEST_TRY_SECONDS": whole, "XCTEST_SIMCTL_SECONDS": "2", "XCTEST_BOOT_SECONDS": "2",
                   "FAKE_STUCK": stuck}
            result = subprocess.run(["bash", "-e", str(SCRIPT)], capture_output=True, text=True, env=env,
                                    timeout=60, check=False)
            calls = (root / "temp/calls").read_text().splitlines() if (root / "temp/calls").exists() else []
            bundles = (root / "temp/bundles").read_text().splitlines() if (root / "temp/bundles").exists() else []
            children = (root / "temp/children").read_text().split() if (root / "temp/children").exists() else []
            # However the run ended, the simulator is shut down last: left booted it kept the whole job open.
            self.assertEqual(calls.pop(), RESET[0])
            self.left_running = [pid for pid in children if _alive(pid)]
            return result, calls, [Path(b).name for b in bundles]

    def test_a_passing_run_runs_once(self):
        result, calls, _ = self.run_script("0")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(calls, ["xcodebuild"])

    def test_an_unusable_destination_boots_again_and_retries_into_a_second_bundle(self):
        result, calls, bundles = self.run_script("70 0")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(calls, ["xcodebuild", *RESET, "xcodebuild"])
        self.assertEqual(bundles, ["RunnerTests.xcresult", "RunnerTests-retry.xcresult"])

    def test_a_failing_test_is_not_retried(self):
        result, calls, _ = self.run_script("65 0")
        self.assertEqual(result.returncode, 65, result.stdout + result.stderr)
        self.assertEqual(calls, ["xcodebuild"])

    def test_a_second_unusable_destination_fails_with_its_code(self):
        result, calls, _ = self.run_script("70 70")
        self.assertEqual(result.returncode, 70, result.stdout + result.stderr)
        self.assertEqual(calls.count("xcodebuild"), 2)

    def test_a_hung_run_is_stopped_and_tried_again_on_an_erased_simulator(self):
        result, calls, _ = self.run_script("hang 0", launch="2")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(calls, ["xcodebuild", *RESET, "xcodebuild"])
        self.assertEqual(self.left_running, [])
        self.assertIn("no test had started", result.stdout)
        self.assertIn("::warning::RunnerTests passed only on the second try", result.stdout)

    def test_a_run_that_hangs_twice_fails(self):
        result, _, _ = self.run_script("hang hang", launch="2")
        self.assertEqual(result.returncode, 124, result.stdout + result.stderr)
        self.assertEqual(self.left_running, [])

    def test_a_slow_run_that_keeps_printing_is_left_alone(self):
        result, calls, _ = self.run_script("slow", launch="2", silence="2")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(calls, ["xcodebuild"])
        self.assertNotIn("::warning::", result.stdout)

    def test_a_hang_names_the_test_that_was_running(self):
        for line, name in (
            ("Test Case '-[RunnerTests.CallKitTests testHang]' started.", "'-[RunnerTests.CallKitTests testHang]'"),
            ('\u25c7 Test "ends the call" started.', '"ends the call"'),
        ):
            with self.subTest(line=line):
                done = "Test Case '-[RunnerTests.CallKitTests testDone]' started.\n" \
                       "Test Case '-[RunnerTests.CallKitTests testDone]' passed (0.1 seconds)."
                result, _, _ = self.run_script("hang 0", silence="2", line=f"{done}\n{line}")
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertIn(f"::error::running when it hung: {name}", result.stdout)
                self.assertNotIn("running when it hung: '-[RunnerTests.CallKitTests testDone]'", result.stdout)

    def test_a_clean_up_command_that_hangs_is_stopped_and_the_second_try_still_runs(self):
        for stuck in ("shutdown", "erase", "bootstatus"):
            with self.subTest(command=stuck):
                result, calls, _ = self.run_script("70 0", stuck=stuck)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(calls, ["xcodebuild", *RESET, "xcodebuild"])
                self.assertIn(f"xcrun simctl {stuck} UDID-1", result.stdout)
                self.assertIn("did not finish in time", result.stdout)
                self.assertEqual(self.left_running, [])

    def test_a_run_that_never_stops_printing_is_ended(self):
        result, calls, _ = self.run_script("slow 0", whole="2")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("the run was not over after 2s", result.stdout)
        self.assertEqual(calls.count("xcodebuild"), 2)

    def test_the_limits_fit_the_step_and_the_step_fits_the_job(self):
        source = SCRIPT.read_text()
        seconds = {name: int(re.search(rf"^{name}=\$\{{\w+:-(\d+)\}}", source, re.M).group(1))
                   for name in ("launch_limit", "silence_limit", "try_limit", "simctl_limit", "boot_limit")}
        self.assertGreaterEqual(seconds["launch_limit"], 14 * 60)
        self.assertGreater(seconds["try_limit"], seconds["launch_limit"])
        worst = 2 * seconds["try_limit"] + 3 * seconds["simctl_limit"] + seconds["boot_limit"]
        job = jobs((WORKFLOWS / "client-ios-ci.yml").read_text())["ios-unit-tests"]
        step = next(s for s in steps(job) if "name: run xctest" in s)
        limit = int(re.search(r"timeout-minutes: (\d+)", step).group(1)) * 60
        self.assertLess(worst, limit)
        self.assertLessEqual(limit, int(re.search(r"^    timeout-minutes: (\d+)", job, re.M).group(1)) * 60 - 30 * 60)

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
                    result, calls, _ = self.run_script(f"{step} 0", launch="2", silence="2", line=line)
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
                result, calls, _ = self.run_script("hang 0", launch="2", silence="2", line=line)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(calls.count("xcodebuild"), 2)


if __name__ == "__main__":
    unittest.main()
