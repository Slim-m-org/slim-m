#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# Usage: backup-image-needed.sh <current-sha>
# Writes backup=true when the backup image's inputs moved since the last run whose backup-image job merged.
set -euo pipefail

current_sha="${1:?usage: backup-image-needed.sh <current-sha>}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

GHCR_PACKAGE=slim-m-backup NEEDED_IF_UNKNOWN=1 exec "$here/image-needed.sh" backup "backup-image / merge" "$current_sha" \
  docker/backup.Dockerfile .github/workflows/backup-image.yml
