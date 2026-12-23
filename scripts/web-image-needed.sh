#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# The web image twin of server-image-needed.sh: asks what the live web image was built from, not what this push touched.
set -euo pipefail

current_sha="${1:?usage: web-image-needed.sh <current-sha>}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# One list, shared with release-latest-allowed.sh, so the two never disagree about what makes a web image.
mapfile -t web_paths < "$here/web-image-paths.txt"

# A client release publishes this image from release.yml, so the package says what is out, not main-builds' history.
GHCR_PACKAGE=slim-m-web NEEDED_IF_UNKNOWN=1 exec "$here/image-needed.sh" web "web-image / merge" "$current_sha" "${web_paths[@]}"
