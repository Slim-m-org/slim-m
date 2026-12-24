#!/bin/sh
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# Fetches the speech model once, checks it against a pinned sha256, then starts the listener.
# The download carries no audio.
set -eu

# fetch <url> <file> <sha256>: a file already there is used as it is.
fetch() {
    [ -f "$2" ] && return 0
    curl -fsSL --retry 3 -o "$2.part" "$1" || return 1
    if [ "$(sha256sum "$2.part" | cut -d' ' -f1)" != "$3" ]; then
        rm -f "$2.part"
        echo "$1 does not match its pinned sha256" >&2
        return 1
    fi
    mv "$2.part" "$2"
}

# Parakeet writes English only, so by default it serves only a community that set English.
case "${LISTENER_ENGINE:-auto}:${WHISPER_LANGUAGE:-auto}" in
    auto:en) LISTENER_ENGINE=parakeet ;;
    auto:*) LISTENER_ENGINE=whisper ;;
esac
export LISTENER_ENGINE

if [ "$LISTENER_ENGINE" = parakeet ]; then
    echo "using the speech model from $PARAKEET_MODEL_URL, downloaded once"
    mkdir -p "$PARAKEET_MODEL"
    fetch "$PARAKEET_MODEL_URL/encoder.int8.onnx" "$PARAKEET_MODEL/encoder.int8.onnx" 6716910b7a0833997fec7a410494c995d70124001a0e9b66d6370d6aced577e0
    fetch "$PARAKEET_MODEL_URL/decoder.int8.onnx" "$PARAKEET_MODEL/decoder.int8.onnx" a5e223392c90e75f8144cdb5eb95af7625db389e39edef2bd1a9c872b3298fe6
    fetch "$PARAKEET_MODEL_URL/joiner.int8.onnx" "$PARAKEET_MODEL/joiner.int8.onnx" 869f43f7d24595c55581ad3bf249a935fb8a71389fbdaa7504b9f46f93140f8a
    fetch "$PARAKEET_MODEL_URL/tokens.txt" "$PARAKEET_MODEL/tokens.txt" dc0b4584ab2e4ddbf888425c076c61b736e7356a015250db7d307e6f1a8188ff
    cp /usr/share/licenses/slimm-listener/NVIDIA-Open-Model-License.txt /usr/share/licenses/slimm-listener/Notice.txt "$PARAKEET_MODEL/"
else
    echo "using the speech model from $WHISPER_MODEL_URL, downloaded once"
    fetch "$WHISPER_MODEL_URL" "$WHISPER_MODEL" "$WHISPER_MODEL_SHA256"
fi

# Text to speech (decision 0142) is optional: PIPER_MODEL= (empty) leaves it off, and a voice that cannot be fetched does not stop the listener.
if [ -n "${PIPER_MODEL:-}" ]; then
    echo "fetching the text to speech voice once from $PIPER_MODEL_URL"
    if ! fetch "$PIPER_MODEL_URL" "$PIPER_MODEL" "$PIPER_MODEL_SHA256" \
        || ! fetch "$PIPER_CONFIG_URL" "$PIPER_MODEL.json" "$PIPER_CONFIG_SHA256"; then
        echo "the voice could not be fetched or did not match its pinned sha256; text to speech stays off" >&2
        unset PIPER_MODEL
    fi
fi

exec /usr/local/bin/slimm-listener
