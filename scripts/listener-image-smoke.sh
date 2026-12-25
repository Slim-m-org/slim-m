#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# listener-image-smoke.sh <image> [models dir]: starts the real listener image and has each engine write down one spoken clip.
# The models are downloaded into the folder, or used from there; without one they are fetched every time.
# Parakeet's library and LiveKit's share C++ code that can clash in one process, which only the finished image shows.
set -euo pipefail

image=$1
volume=()
if [[ -n "${2:-}" ]]; then
    mkdir -p "$2"
    # The image's own user writes there.
    chmod 777 "$2"
    volume=(-v "$(realpath "$2"):/models")
fi
name="listener-smoke-$$"
secret=$(head -c 32 /dev/urandom | sha256sum | cut -c1-64)
clip=$(mktemp)
trap 'docker rm -fv "$name" >/dev/null 2>&1 || true; rm -f "$clip"' EXIT

curl -fsSL --proto '=https' --tlsv1.2 --retry 3 -o "$clip" \
    https://huggingface.co/csukuangfj2/sherpa-onnx-nemo-parakeet-unified-en-0.6b-int8-non-streaming/resolve/8c3a10fb13408c7a7054f6898958bf1c64a8d6c7/test_wavs/0.wav
echo "5fceacff0315d49cb59fcc505bcecf1ed5f2f35c2897b1e65a59f30e5d922150  $clip" | sha256sum -c -

for engine in parakeet whisper; do
    docker run -d --name "$name" -p 127.0.0.1::9400 --read-only --tmpfs /tmp "${volume[@]}" \
        -e LISTENER_SECRET="$secret" -e LISTENER_ENGINE="$engine" -e WHISPER_LANGUAGE=en -e PIPER_MODEL= "$image" >/dev/null
    address=$(docker port "$name" 9400/tcp | head -1)
    ready=
    for _ in $(seq 1 150); do
        if curl -fsS "http://$address/healthz" >/dev/null 2>&1; then ready=1; break; fi
        [[ "$(docker inspect -f '{{.State.Running}}' "$name")" == true ]] || break
        sleep 2
    done
    if docker logs "$name" 2>&1 | grep -q "whisper writes the captions"; then echo "$engine fell back to whisper" >&2; exit 1; fi
    if [[ -z "$ready" ]]; then docker logs "$name" >&2; echo "$engine did not start" >&2; exit 1; fi
    text=$(curl -fsS -H "Authorization: Bearer $secret" --data-binary @"$clip" "http://$address/v1/transcribe") \
        || { docker logs "$name" >&2; echo "$engine failed on the clip" >&2; exit 1; }
    echo "$engine: $text"
    grep -qi "the old portrait" <<<"$text" || { echo "$engine did not write what was said" >&2; exit 1; }
    docker rm -fv "$name" >/dev/null
done
