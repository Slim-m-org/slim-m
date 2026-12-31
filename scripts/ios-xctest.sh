#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# Runs RunnerTests on simulator SIM_UDID, with one second try on a reset simulator after a hang or exit 70; see docs/ci-details.md.
set +e -uo pipefail

# A healthy run can be silent for over 11 minutes while the app launches, so only the silence after the first test is short.
launch_limit=${XCTEST_LAUNCH_SECONDS:-840}
silence_limit=${XCTEST_SILENCE_SECONDS:-180}
# Ends a run that never stops printing; two of these and the reset stay inside the step's 40 minutes.
try_limit=${XCTEST_TRY_SECONDS:-960}
simctl_limit=${XCTEST_SIMCTL_SECONDS:-60}
boot_limit=${XCTEST_BOOT_SECONDS:-240}
temp=${RUNNER_TEMP:?}
udid=${SIM_UDID:-}
log="$temp/xctest.log"
export NSUnbufferedIO=YES

xctestrun=$(find "$HOME/Library/Developer/Xcode/DerivedData" -maxdepth 4 -path '*/Build/Products/*.xctestrun' -print -quit)
if [ -z "$xctestrun" ]; then
  echo "::error::build-for-testing wrote no .xctestrun"
  exit 1
fi

# shellcheck disable=SC2329 # run in the background, which shellcheck cannot follow
attempt() {
  local bundle=$1
  xcodebuild test-without-building \
    -xctestrun "$xctestrun" \
    -destination "id=$udid" \
    -only-testing:RunnerTests \
    -parallel-testing-enabled NO \
    -resultBundlePath "$bundle" \
    | tee "$log" | xcpretty
  return "${PIPESTATUS[0]}"
}

# The pid and every descendant of it, so nothing this script did not start is ever signalled.
tree() {
  ps -A -o pid= -o ppid= | awk -v root="$1" '
    { kids[$2] = kids[$2] " " $1 }
    END { queue = root; while (split(queue, at, " ") > 0) { queue = ""; for (i in at) { print at[i]; queue = queue kids[at[i]] } } }'
}

stop() {
  local pid=$1 pids
  pids=$(tree "$pid")
  # shellcheck disable=SC2086 # one argument per pid
  kill -TERM $pids 2>/dev/null
  sleep 1
  # shellcheck disable=SC2086
  kill -KILL $pids 2>/dev/null
  sleep 1
  # Waiting on a process the kernel will not end would hang this script too.
  case "$(ps -o state= -p "$pid")" in
    '' | Z*) wait "$pid" 2>/dev/null ;;
    *) echo "::warning::process $pid did not end when killed" ;;
  esac
}

# Time is read from the clock: counting sleeps let a limit stretch several times over on a slow runner.
limited() {
  local end=$((SECONDS + $1)) pid
  shift
  "$@" &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$SECONDS" -ge "$end" ]; then
      echo "::warning::'$*' did not finish in time and was stopped"
      stop "$pid"
      return 124
    fi
    sleep 0.2
  done
  wait "$pid"
}

# Runs one attempt and stops it when it makes no progress; the reason is left in $hung.
watched() {
  local pid begun=$SECONDS changed=$SECONDS size=-1 now
  hung=
  rm -f "$log"
  attempt "$1" &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if grep -qE '^Test Suite |^Test Case |Test run started' "$log" 2>/dev/null; then
      now=$(wc -c <"$log")
      if [ "$now" != "$size" ]; then
        size=$now
        changed=$SECONDS
      elif [ $((SECONDS - changed)) -ge "$silence_limit" ]; then
        hung="no output for ${silence_limit}s after the tests had started"
      fi
    elif [ $((SECONDS - begun)) -ge "$launch_limit" ]; then
      hung="no test had started after ${launch_limit}s"
    fi
    [ $((SECONDS - begun)) -lt "$try_limit" ] || hung="${hung:-the run was not over after ${try_limit}s}"
    if [ -n "$hung" ]; then
      echo "::warning::stopping xcodebuild: $hung"
      name_running_tests
      stop "$pid"
      return 124
    fi
    sleep 0.5
  done
  wait "$pid"
}

name_running_tests() {
  local names
  names=$(awk '
    /^Test Case .* started/ { sub(/^Test Case /, ""); sub(/ started.*/, ""); running[$0] = 1; next }
    /^Test Case .* (passed|failed|skipped)/ { sub(/^Test Case /, ""); sub(/ (passed|failed|skipped).*/, ""); delete running[$0]; next }
    /Test run / { next }
    /Test .* started\.$/ { sub(/^[^[:alnum:]]*Test /, ""); sub(/ started\.$/, ""); running[$0] = 1; next }
    /Test .* (passed|failed|skipped)/ { sub(/^[^[:alnum:]]*Test /, ""); sub(/ (passed|failed|skipped).*/, ""); delete running[$0] }
    END { for (name in running) print name }' "$log" 2>/dev/null)
  if [ -n "$names" ]; then
    printf '%s\n' "$names" | sed 's/^/::error::running when it hung: /'
  elif grep -qE '^Test Suite |^Test Case |Test run started' "$log" 2>/dev/null; then
    echo "no test was running when it hung; the last lines follow"
  else
    echo "no test had started: the app was still being launched on the simulator"
  fi
}

reset_simulator() {
  limited "$simctl_limit" xcrun simctl shutdown "$udid"
  limited "$simctl_limit" xcrun simctl erase "$udid" || echo "::warning::the simulator was not erased"
  limited "$boot_limit" xcrun simctl bootstatus "$udid" -b
}

# shellcheck disable=SC2329 # called by the trap below
close_simulator() {
  # Left booted, the simulator's daemons kept GitHub's "Complete job" open until the job's time limit, with every test passed.
  limited "$simctl_limit" xcrun simctl shutdown "$udid" || echo "::warning::the simulator was not shut down"
}
trap close_simulator EXIT

raw_tail() {
  echo "raw xcodebuild output, last $1 lines:"
  tail -n "$1" "$log"
}

watched "$temp/RunnerTests.xcresult"
code=$?
if [ "$code" -ne 70 ] && [ "$code" -ne 124 ]; then
  [ "$code" -eq 0 ] || raw_tail 200
  exit "$code"
fi

# XCTest's two lines and Swift Testing's; a hang or a dead simulator after one of them is still a failing test.
failed="^Test Case .* failed|: error: -\\[|^[^[:alnum:]]*Test .* (failed after|recorded an issue)"
if grep -Eq "$failed" "$log"; then
  echo "::error::xcodebuild exited $code after a test had failed, so it is not tried again"
  grep -E "$failed" "$log"
  raw_tail 200
  exit "$code"
fi

first=${hung:-"xcodebuild exited $code"}
echo "::warning::$first, which is the simulator or the run, not a test; erasing the simulator and trying once more"
raw_tail 50
reset_simulator
watched "$temp/RunnerTests-retry.xcresult"
code=$?
if [ "$code" -eq 0 ]; then
  echo "::warning::RunnerTests passed only on the second try (first: $first)"
else
  raw_tail 200
fi
exit "$code"
