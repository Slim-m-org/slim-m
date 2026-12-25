#!/bin/sh
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# Fetches the speech model once, checks it against a pinned sha256, then starts the listener.
# The download carries no audio.
set -eu

# fetch <url> <file> <sha256>: a file already there is used as it is.
fetch() {
    url=$1 to=$2 pinned=$3
    [ -f "$to" ] && return 0
    if ! curl -fsSL --retry 3 -o "$to.part" "$url"; then
        rm -f "$to.part"
        return 1
    fi
    if [ "$(sha256sum "$to.part" | cut -d' ' -f1)" != "$pinned" ]; then
        rm -f "$to.part"
        echo "$url does not match its pinned sha256" >&2
        return 1
    fi
    mv "$to.part" "$to"
}

# parakeet_file <name> <sha256>: like fetch, but a damaged file is fetched again, since the engine cannot start with one.
parakeet_file() {
    name=$1 sum=$2
    file="$PARAKEET_MODEL/$name"
    if [ -f "$file" ] && [ "$(sha256sum "$file" | cut -d' ' -f1)" != "$sum" ]; then
        echo "$file is damaged, fetching it again" >&2
        rm -f "$file" || return 1
    fi
    fetch "$PARAKEET_MODEL_URL/$name" "$file" "$sum"
}

fetch_parakeet() {
    mkdir -p "$PARAKEET_MODEL" \
        && parakeet_file encoder.int8.onnx 6716910b7a0833997fec7a410494c995d70124001a0e9b66d6370d6aced577e0 \
        && parakeet_file decoder.int8.onnx a5e223392c90e75f8144cdb5eb95af7625db389e39edef2bd1a9c872b3298fe6 \
        && parakeet_file joiner.int8.onnx 869f43f7d24595c55581ad3bf249a935fb8a71389fbdaa7504b9f46f93140f8a \
        && parakeet_file tokens.txt dc0b4584ab2e4ddbf888425c076c61b736e7356a015250db7d307e6f1a8188ff || return 1
    # A folder mounted read-only already has the model, and must not stop the start.
    cp /usr/share/licenses/slimm-listener/NVIDIA-Open-Model-License.txt /usr/share/licenses/slimm-listener/Notice.txt "$PARAKEET_MODEL/" || true
}

# Parakeet writes English only, so by default it serves only a community that set English.
case "${LISTENER_ENGINE:-auto}:${WHISPER_LANGUAGE:-auto}" in
    auto:en) LISTENER_ENGINE=parakeet ;;
    auto:*) LISTENER_ENGINE=whisper ;;
    # An engine named outright stays, and the listener refuses one it does not know.
    *) ;;
esac

if [ "$LISTENER_ENGINE" = parakeet ]; then
    echo "using the speech model from $PARAKEET_MODEL_URL, downloaded once"
    if ! fetch_parakeet; then
        echo "Parakeet could not be fetched, so whisper writes the captions until the next start; is there a way out to the internet, and 700 MB free on the volume?" >&2
        LISTENER_ENGINE=whisper
    fi
fi
export LISTENER_ENGINE

if [ "$LISTENER_ENGINE" = whisper ]; then
    echo "using the speech model from $WHISPER_MODEL_URL, downloaded once"
    # Waiting here instead of exiting, or the restart policy asks the download site again every few seconds.
    until fetch "$WHISPER_MODEL_URL" "$WHISPER_MODEL" "$WHISPER_MODEL_SHA256"; do
        echo "the speech model could not be fetched; trying again in five minutes" >&2
        sleep 300
    done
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
