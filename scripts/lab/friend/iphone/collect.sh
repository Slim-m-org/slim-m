#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#
# Puts beside the story's own files what it could not save itself when it was cut off: collect.sh <lab folder>
set -uo pipefail
shopt -s nullglob

lab=$1
end=$lab/out/end
mkdir -p "$end"

# A Mac has no `timeout`; nothing here may hang, or nothing would be uploaded.
within() { perl -e 'alarm shift; exec @ARGV or exit 127' "$@"; }

within 30 xcrun simctl io booted screenshot "$end/phone.png" || true
within 30 screencapture -x "$end/mac.png" || true
for log in "$lab"/phone/driver-*.log ~/Library/Logs/DiagnosticReports/*.ips; do cp "$log" "$end/"; done
for log in "$lab"/out/private/round-*/*/servers/*.log; do
  space=${log%/servers/*}
  round=${space%/*}
  cp "$log" "$end/${round##*/}-${space##*/}-${log##*/}"
done
for log in "$end"/driver-*.log; do tail -n 40 "$log"; done
if [ -f "$lab/out/rounds.json" ] && [ ! -f "$lab/out/told" ]; then
  within 30 "$RUNNER_TEMP/venv/bin/python" scripts/lab/iphone_story.py table "$lab/out" || true
fi
find "$lab/out" -path "$lab/out/private" -prune -o -type f -print | wc -l
