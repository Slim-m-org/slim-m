#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#
# Whether the simulated phone's own iOS can read Ogg: try.sh <lab folder>
# The app calls every clip that is not a wav an mp3, so each is tried under that name, too. The clips are a made tone of one second.
set -euo pipefail

lab=$1
here=$(dirname "$0")
mkdir -p "$lab/clips" "$lab/out"
for clip in control.wav vorbis.ogg opus.ogg; do cp "$here/$clip" "$lab/clips/"; done
for kind in vorbis opus; do cp "$here/$kind.ogg" "$lab/clips/$kind.mp3"; done
version=$(xcrun --sdk iphonesimulator --show-sdk-version)
xcrun --sdk iphonesimulator swiftc -target "arm64-apple-ios$version-simulator" "$here/read.swift" -o "$lab/clips/read"
xcrun simctl spawn "$(cat "$lab/phone/iphone")" "$lab/clips/read" "$lab"/clips/*.* 2>&1 | tee "$lab/out/clips.txt"
