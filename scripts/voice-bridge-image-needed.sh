#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# Usage: voice-bridge-image-needed.sh <current-sha>
# Writes voice-bridge=true when the voice-bridge image's inputs moved since the last run whose voice-bridge-image job merged.
set -euo pipefail

current_sha="${1:?usage: voice-bridge-image-needed.sh <current-sha>}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

GHCR_PACKAGE=slim-m-voice-bridge NEEDED_IF_UNKNOWN=1 exec "$here/image-needed.sh" voice-bridge "voice-bridge-image / merge" "$current_sha" \
  voice-bridge/ docker/voice-bridge.Dockerfile .github/workflows/voice-bridge-image.yml
