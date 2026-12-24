#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# Usage: drop-stale-latest-tags.sh <image> <commit>, one tag per line on stdin.
# Prints the tags, without main and latest when :latest already holds a newer commit.
# Run right before tagging: an answer from before the build, or from the run being re-run, is out of date.
set -euo pipefail

image="${1:?usage: drop-stale-latest-tags.sh <image> <commit>}"
commit="${2:?usage: drop-stale-latest-tags.sh <image> <commit>}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tags="$(cat)"

if grep -qxE 'main|latest' <<<"$tags" && [[ "$(bash "$here/main-latest-allowed.sh" "$image" "$commit")" != "true" ]]; then
  tags="$(grep -vxE 'main|latest' <<<"$tags" || true)"
fi
printf '%s\n' "$tags"
