#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# Usage: fetch-piper-for-tests.sh <dest-dir>
# Downloads the Piper build and English voice docker/listener.Dockerfile pins, checks each sha256, and
# prints the two variables crates/slimm-listener/tests/real_tts.rs reads. The pins come from the Dockerfile
# so the image and the test cannot drift apart.
set -euo pipefail

dest="${1:?usage: fetch-piper-for-tests.sh <dest-dir>}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
dockerfile="$here/../docker/listener.Dockerfile"

pick() { grep -m1 -oE "$1" "$dockerfile" | sed -E "s/$2//"; }
piper_sum="$(pick 'amd64\) arch=x86_64; sum=[0-9a-f]{64}' '.*sum=')"
piper_url="$(pick 'https://github.com/rhasspy/piper/releases/download/[^"]*piper_linux_' '$')x86_64.tar.gz"
model_url="$(pick 'PIPER_MODEL_URL=[^ ]*' 'PIPER_MODEL_URL=')"
model_sum="$(pick 'PIPER_MODEL_SHA256=[0-9a-f]{64}' 'PIPER_MODEL_SHA256=')"
config_url="$(pick 'PIPER_CONFIG_URL=[^ ]*' 'PIPER_CONFIG_URL=')"
config_sum="$(pick 'PIPER_CONFIG_SHA256=[0-9a-f]{64}' 'PIPER_CONFIG_SHA256=')"
for value in "$piper_sum" "$piper_url" "$model_url" "$model_sum" "$config_url" "$config_sum"; do
  [[ -n "$value" ]] || { echo "could not read the Piper pins from $dockerfile" >&2; exit 1; }
done

mkdir -p "$dest"
fetch() { curl --proto '=https' --tlsv1.2 -fsSL --retry 3 -o "$1" "$2"; echo "$3  $1" | sha256sum --check --quiet; }
fetch "$dest/piper.tar.gz" "$piper_url" "$piper_sum"
tar -xzf "$dest/piper.tar.gz" -C "$dest"
fetch "$dest/voice.onnx" "$model_url" "$model_sum"
fetch "$dest/voice.onnx.json" "$config_url" "$config_sum"

echo "LISTENER_TEST_PIPER_BIN=$dest/piper/piper"
echo "LISTENER_TEST_PIPER_MODEL=$dest/voice.onnx"
