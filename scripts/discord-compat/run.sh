#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# Runs a real discord.js and a real discord.py bot against a server of its own; see person.py and person_places.py.
# usage: scripts/discord-compat/run.sh [discordjs|discordpy ...]     (SLIMM_SERVER_BIN skips the build)
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
bin="${SLIMM_SERVER_BIN:-}"
if [[ -z "$bin" ]]; then
  (cd "$root" && SQLX_OFFLINE=true cargo build --bin slimm-server)
  bin="${CARGO_TARGET_DIR:-$root/target}/debug/slimm-server"
fi
bots=("$@")
[[ ${#bots[@]} -gt 0 ]] || bots=(discordjs discordpy)

net=move-api-net gateway=10.213.78.1 port=8481
work="$(mktemp -d)"
server=""
# shellcheck disable=SC2329 # the trap below calls it
cleanup() {
  for bot in "${bots[@]}"; do docker rm -f "move-api-$bot" >/dev/null 2>&1 || true; done
  [[ -z "$server" ]] || kill "$server" 2>/dev/null || true
  docker network rm "$net" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

# Internal: the bots reach this machine's end of the bridge and nothing beyond it.
docker network create --internal --subnet 10.213.78.0/24 --gateway "$gateway" "$net" >/dev/null
mkdir -p "$work/media"
SLIMM_BIND_ADDRESS="$gateway" SLIMM_PORT="$port" SLIMM_DATABASE_PATH="$work/slimm.db" \
  SLIMM_ATTACHMENTS_DIR="$work/media" SLIMM_LOG=warn "$bin" >"$work/server.log" 2>&1 &
server=$!

status=0
for bot in "${bots[@]}"; do
  docker build -q -t "move-api-$bot" "$here/$bot" >/dev/null
  for side in person.py person_places.py; do
    python3 -I "$here/$side" "http://$gateway:$port" "$net" "$bot" "$work" || status=1
  done
done
[[ "$status" == 0 ]] || tail -n 40 "$work/server.log"
exit "$status"
