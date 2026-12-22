#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# Usage: listener-image-needed.sh <current-sha>
# Writes listener=true when the listener image's inputs moved since the last run whose listener-image job succeeded.
set -euo pipefail

current_sha="${1:?usage: listener-image-needed.sh <current-sha>}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

GHCR_PACKAGE=slim-m-listener NEEDED_IF_UNKNOWN=1 exec "$here/image-needed.sh" listener listener-image "$current_sha" \
  crates/slimm-listener/ 'docker/listener*'
