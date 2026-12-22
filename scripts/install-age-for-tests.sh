#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# Installs the age release the backup image pins (docker/backup.Dockerfile) into $1, default /usr/local/bin.
# Reads the URL and sha256 from that Dockerfile so the image and the real-age tests cannot drift apart.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
dest="${1:-/usr/local/bin}"
dockerfile="$here/../docker/backup.Dockerfile"

sum="$(grep -m1 -oE 'sha256:[0-9a-f]{64}' <<<"$(grep -A2 -m1 -E 'AS age-amd64' "$dockerfile")")"
url="$(grep -m1 -oE 'https://[^ ]*linux-amd64\.tar\.gz' "$dockerfile")"
[[ -n "$sum" && -n "$url" ]] || { echo "could not read the age pin from $dockerfile" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 3 -o "$work/age.tar.gz" "$url"
echo "${sum#sha256:}  $work/age.tar.gz" | sha256sum --check --quiet
tar -xzf "$work/age.tar.gz" -C "$work" --strip-components=1 age/age age/age-keygen
install -m 0755 "$work/age" "$work/age-keygen" "$dest"
