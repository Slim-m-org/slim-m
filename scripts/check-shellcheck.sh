#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#
# Lints every tracked shell script with shellcheck, at the digest the runner uses.
# The runner's preinstalled shellcheck and the `stable` image are different versions that disagree, so neither is trusted.
set -euo pipefail

mapfile -t scripts < <({ git ls-files '*.sh'; git grep -lE '^#!(/usr/bin/env )?(/bin/)?(ba)?sh$' -- ':(exclude)*.sh'; } | sort -u)
printf 'checking %d scripts\n' "${#scripts[@]}"
image=koalaman/shellcheck@sha256:bb596a0d169b85ddd81d8b6d3a2ff6d5baf5fca10b97f575ebc647c3dff62b3d
docker run --rm -v "$PWD":/repo -w /repo "$image" "${scripts[@]}"

# actionlint never opens a composite action, so their run blocks are linted here.
blocks="$(mktemp -d)"
trap 'rm -rf "$blocks"' EXIT
python3 scripts/lib/composite_run_blocks.py .github/actions "$blocks"
chmod 755 "$blocks"
cd "$blocks"
printf 'checking %d run blocks of composite actions\n' "$(find . -name '*.sh' | wc -l)"
# The excluded codes are the ones actionlint leaves out for the same reason: neither an expression nor a step's env is visible here.
docker run --rm -v "$blocks":/blocks:ro -w /blocks "$image" \
  --shell=bash --exclude=SC1091,SC2194,SC2050,SC2154,SC2157,SC2043,SC2153 -- *.sh
