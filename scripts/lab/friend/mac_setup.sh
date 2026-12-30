#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#
# Gets a rented Mac ready for the lab's friends. It changes the machine, so it runs nowhere else.
#   mac_setup.sh camera   puts the made-up camera into the WebRTC plugin, before an app is built
#   mac_setup.sh sound    two silent loopback devices, one as everybody's microphone, one as the loudspeaker, and a reader for pictures
#   mac_setup.sh desk     a tidy desk, and the one right that no window can give: recording the screen
#   mac_setup.sh before   the last released app before this one, into the folder given
set -euo pipefail
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "only for a rented Mac" >&2; exit 1; }

here=$(cd "$(dirname "$0")" && pwd)
app=top.npcserver.slimm

camera() {
  local plugin
  plugin=$(python3 - "$here/../../../client/.dart_tool/package_config.json" <<'PY'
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
  brew install switchaudio-osx sox tesseract
  brew install --cask blackhole-2ch blackhole-16ch
  brew list --formula --versions switchaudio-osx sox tesseract
  brew list --cask --versions blackhole-2ch blackhole-16ch
  sudo killall coreaudiod || true
  for _ in $(seq 30); do
    SwitchAudioSource -a | grep -q "BlackHole 16ch" && break
    sleep 1
  done
  SwitchAudioSource -t input -s "BlackHole 2ch"
  SwitchAudioSource -t output -s "BlackHole 16ch"
  SwitchAudioSource -t system -s "BlackHole 16ch"
  # Both have to give back what is played into them, or every later sentence would count as lost.
  local device heard="$RUNNER_TEMP/heard.wav"
  for device in "BlackHole 2ch" "BlackHole 16ch"; do
    sox -q -n -r 48000 -c 2 -t coreaudio "$device" synth 4 sine 440 gain -10 &
    sleep 1
    sox -q -t coreaudio "$device" "$heard" trim 0 1.5 remix 1,2
    wait
    sox "$heard" -n stat 2>&1 | awk -v device="$device" '/Maximum amplitude/ { print device, "gives back", $3; if ($3 > 0.05) ok = 1 } END { exit !ok }'
  done
}

desk() {
  defaults write com.apple.dock autohide -bool true
  killall Dock || true
  defaults write -g ApplePersistenceIgnoreState -bool true
  # A person switches this on in System Settings and starts the app again; there is no window with a yes for it.
  sudo sqlite3 "/Library/Application Support/com.apple.TCC/TCC.db" "INSERT OR REPLACE INTO access
    (service, client, client_type, auth_value, auth_reason, auth_version, indirect_object_identifier, last_modified)
    VALUES ('kTCCServiceScreenCapture', '$app', 0, 2, 4, 1, 'UNUSED', strftime('%s', 'now'));" ||
    echo "::warning::the right to record the screen could not be written down, so sharing the screen cannot work"
  sudo sqlite3 "/Library/Application Support/com.apple.TCC/TCC.db" \
    "SELECT service, client, auth_value FROM access WHERE client = '$app' OR service IN ('kTCCServiceAccessibility', 'kTCCServicePostEvent', 'kTCCServiceScreenCapture', 'kTCCServiceMicrophone');" || true
  sw_vers
  system_profiler SPDisplaysDataType | grep -i resolution || true
}

before() {
  local to=$1 version=0.173.0 sum=f258360ef3ac8d1c0620cf1f336d697662e8006f764a4e91955a1b30760ac24f
  local zip="$RUNNER_TEMP/before.zip"
  curl -fsSL --retry 3 -o "$zip" "https://github.com/Slim-m-org/slim-m/releases/download/client-v$version/slim-m-client-$version-macos.zip"
  echo "$sum  $zip" | shasum -a 256 -c -
  mkdir -p "$to"
  ditto -x -k "$zip" "$to"
  ls "$to"
}

"$@"
