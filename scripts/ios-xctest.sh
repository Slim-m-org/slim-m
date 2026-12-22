#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# Runs RunnerTests on simulator SIM_UDID and retries once on exit 70 or a hang; see docs/ci-details.md.
set +e -uo pipefail

limit=${XCTEST_LIMIT_SECONDS:-600}
temp=${RUNNER_TEMP:?}
udid=${SIM_UDID:-}

xctestrun=$(find "$HOME/Library/Developer/Xcode/DerivedData" -maxdepth 4 -path '*/Build/Products/*.xctestrun' -print -quit)
if [ -z "$xctestrun" ]; then
  echo "::error::build-for-testing wrote no .xctestrun"
  exit 1
fi

# shellcheck disable=SC2329 # run through limited(), which shellcheck cannot follow
attempt() {
  local bundle=$1
  xcodebuild test-without-building \
    -xctestrun "$xctestrun" \
    -destination "id=$udid" \
    -only-testing:RunnerTests \
    -parallel-testing-enabled NO \
    -resultBundlePath "$bundle" \
    | tee "$temp/xctest.log" | xcpretty
  return "${PIPESTATUS[0]}"
}


# Job control gives the background job its own process group, so the kill reaches xcodebuild and not only the subshell.
set -m
limited() {
  local seconds=$1 pid waited=0
  shift
  "$@" &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$waited" -ge $((seconds * 5)) ]; then
      echo "::warning::no result after ${seconds}s, killing the run"
      kill -TERM -- "-$pid" 2>/dev/null
      sleep 1
      kill -KILL -- "-$pid" 2>/dev/null
      wait "$pid" 2>/dev/null
      return 124
    fi
    sleep 0.2
    waited=$((waited + 1))
  done
  wait "$pid"
}

limited "$limit" attempt "$temp/RunnerTests.xcresult"
code=$?
if [ "$code" -ne 70 ] && [ "$code" -ne 124 ]; then
  [ "$code" -eq 0 ] || { echo "raw xcodebuild output, last 200 lines:"; tail -n 200 "$temp/xctest.log"; }
  exit "$code"
fi

# XCTest's two lines and Swift Testing's; a hang or a dead simulator after one of them is still a failing test.
failed="^Test Case .* failed|: error: -\\[|^[^[:alnum:]]*Test .* (failed after|recorded an issue)"
if grep -Eq "$failed" "$temp/xctest.log"; then
  echo "::error::xcodebuild exited $code after a test had failed, so it is not tried again"
  grep -E "$failed" "$temp/xctest.log"
  echo "raw xcodebuild output, last 200 lines:"
  tail -n 200 "$temp/xctest.log"
  exit "$code"
fi

echo "::warning::xcodebuild exited $code, which is the simulator or the run, not a test; waiting for the simulator and trying once more"
tail -n 50 "$temp/xctest.log"
limited 300 xcrun simctl bootstatus "$udid" -b
limited "$limit" attempt "$temp/RunnerTests-retry.xcresult"
code=$?
[ "$code" -eq 0 ] || { echo "raw xcodebuild output, last 200 lines:"; tail -n 200 "$temp/xctest.log"; }
exit "$code"
