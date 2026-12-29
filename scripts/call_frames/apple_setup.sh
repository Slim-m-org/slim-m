#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#
# Gets a rented Mac ready for apple_calls.py. Lab only.
#   apple_setup.sh camera             puts the made-up camera into the WebRTC plugin, before the app is built
#   apple_setup.sh sound              a silent loudspeaker and a microphone that speaks, before a simulator boots
#   apple_setup.sh people <app> <dir> a copy of the Mac app per person, each with an id and so a folder of its own
#   apple_setup.sh phone <app> <dir>  boots an iPhone simulator with the app in it
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
id=top.npcserver.slimm

camera() {
  local plugin
  plugin=$(python3 - "$here/../../client/.dart_tool/package_config.json" <<'PY'
import json
import sys
import urllib.parse

with open(sys.argv[1]) as config:
    for package in json.load(config)["packages"]:
        if package["name"] == "flutter_webrtc":
            print(urllib.parse.unquote(urllib.parse.urlparse(package["rootUri"]).path))
PY
  )
  patch -d "$plugin" -p1 < "$here/made-up-camera.patch"
}

sound() {
  brew install switchaudio-osx sox
  brew install --cask blackhole-2ch blackhole-16ch
  sudo killall coreaudiod || true
  for _ in $(seq 30); do
    SwitchAudioSource -a | grep -q "BlackHole 16ch" && break
    sleep 1
  done
  SwitchAudioSource -a
  # What an app plays goes into the 16ch device and nowhere, so that nobody hears themselves.
  SwitchAudioSource -t input -s "BlackHole 2ch"
  SwitchAudioSource -t output -s "BlackHole 16ch"
  SwitchAudioSource -t system -s "BlackHole 16ch"
  say -o "$RUNNER_TEMP/speech.aiff" "The quick brown fox jumps over the lazy dog, and then it tells everybody in the call about it, twice."
  sox "$RUNNER_TEMP/speech.aiff" -r 48000 -c 2 "$RUNNER_TEMP/speech.wav"
  nohup sox -q "$RUNNER_TEMP/speech.wav" -t coreaudio "BlackHole 2ch" repeat - > "$RUNNER_TEMP/speech.log" 2>&1 &
  sleep 3
  sox -q -t coreaudio "BlackHole 2ch" "$RUNNER_TEMP/heard.wav" trim 0 3
  sox "$RUNNER_TEMP/heard.wav" -n stat 2>&1 | tee "$RUNNER_TEMP/heard.txt"
  # A silent microphone would make every call look sealed and say nothing.
  awk '/Maximum amplitude/ { if ($3 > 0.01) ok = 1 } END { exit !ok }' "$RUNNER_TEMP/heard.txt"
}

people() {
  local app=$1 folder=$2 who rights
  mkdir -p "$folder/mac"
  rights="$RUNNER_TEMP/rights.plist"
  codesign -d --entitlements - --xml "$app" > "$rights"
  for who in ann bob cid; do
    ditto "$app" "$folder/mac/$who.app"
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $id.$who" "$folder/mac/$who.app/Contents/Info.plist"
    codesign --force --sign - --entitlements "$rights" "$folder/mac/$who.app"
    codesign --verify --deep "$folder/mac/$who.app"
  done
}

phone() {
  local app=$1 folder=$2 device
  device=$(xcrun simctl list devices available -j | python3 -c '
import json
import sys

for runtime, devices in sorted(json.load(sys.stdin)["devices"].items(), reverse=True):
    for device in devices:
        if "iOS" in runtime and device["name"].startswith("iPhone"):
            print(device["udid"])
            sys.exit()
sys.exit("no iPhone simulator on this runner")')
  mkdir -p "$folder"
  echo "$device" > "$folder/simulator"
  xcrun simctl boot "$device"
  xcrun simctl bootstatus "$device" -b
  xcrun simctl install "$device" "$app"
  xcrun simctl privacy "$device" grant microphone "$id"
}

"$@"
