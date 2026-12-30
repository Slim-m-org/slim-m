#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# Usage: scripts/capture-tests.sh <0|1>; runs every second UI snapshot file of the app in capture mode.
set -euo pipefail
half=$1
cd "$(dirname "$0")/../client/packages/app"
files=()
i=0
for f in test/ui_snapshot_*_test.dart test/snapshots/ui_snapshot_*_test.dart; do
  if [ $((i % 2)) -eq "$half" ]; then files+=("$f"); fi
  i=$((i + 1))
done
printf 'half %s: %d of %d files\n' "$half" "${#files[@]}" "$i"
if [ "${#files[@]}" -eq 0 ]; then echo "::error::no capture files in half $half"; exit 1; fi
SLIMM_UI_SNAPSHOTS=1 flutter test "${files[@]}"
