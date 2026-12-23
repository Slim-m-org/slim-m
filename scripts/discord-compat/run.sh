#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# Runs a real discord.js and a real discord.py bot, see person.py, person_places.py and content.py.
# A third one reads the gateway with erlpack, see terms.py. All side by side, each with a server of its own.
# usage: scripts/discord-compat/run.sh [discordjs|discordpy|erlpack ...]     (SLIMM_SERVER_BIN skips the build)
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
bin="${SLIMM_SERVER_BIN:-}"
if [[ -z "$bin" ]]; then
  (cd "$root" && SQLX_OFFLINE=true cargo build --bin slimm-server)
  bin="${CARGO_TARGET_DIR:-$root/target}/debug/slimm-server"
fi
bots=("$@")
[[ ${#bots[@]} -gt 0 ]] || bots=(discordjs discordpy erlpack)

# Another name and subnet let two of these run at once. Each library takes one subnet, from this one on.
name="${COMPAT_NAME:-move-api}" subnet="${COMPAT_SUBNET:-10.213.78}" port=8481
work="$(mktemp -d)"
pids=()
# shellcheck disable=SC2329 # the trap below calls it
cleanup() {
  [[ ${#pids[@]} -eq 0 ]] || kill "${pids[@]}" 2>/dev/null || true
  for bot in "${bots[@]}"; do
    docker rm -f "$name-$bot" >/dev/null 2>&1 || true
    docker network rm "$name-$bot" >/dev/null 2>&1 || true
  done
  rm -rf "$work"
}
trap cleanup EXIT

serve() {
  local bot="$1" gateway="$2"
  # Internal: the bot reaches this machine's end of the bridge and nothing beyond it.
  docker network create --internal --subnet "${gateway%.*}.0/24" --gateway "$gateway" "$name-$bot" >/dev/null
  mkdir -p "$work/$bot/media"
  SLIMM_BIND_ADDRESS="$gateway" SLIMM_PORT="$port" SLIMM_DATABASE_PATH="$work/$bot/slimm.db" \
    SLIMM_ATTACHMENTS_DIR="$work/$bot/media" SLIMM_LOG=warn "$bin" >"$work/$bot/server.log" 2>&1 &
  pids+=("$!")
}

check() {
  local bot="$1" gateway="$2" status=0 round_pid="" rounds=(person person_places content)
  [[ "$bot" != erlpack ]] || rounds=(terms)
  trap 'kill "$round_pid" 2>/dev/null; exit 143' TERM
  docker build -q -t "$name-$bot" "$here/$bot" >/dev/null || return 1
  for round in "${rounds[@]}"; do
    python3 -I "$here/$round.py" "http://$gateway:$port" "$name-$bot" "$bot" "$work/$bot" &
    round_pid="$!"
    wait "$round_pid" || status=1
  done
  [[ "$status" == 0 ]] || tail -n 40 "$work/$bot/server.log"
  return "$status"
}

checks=()
for at in "${!bots[@]}"; do
  bot="${bots[$at]}" gateway="${subnet%.*}.$((${subnet##*.} + at)).1"
  serve "$bot" "$gateway"
  check "$bot" "$gateway" >"$work/$bot/check.log" 2>&1 &
  checks+=("$!")
  pids+=("$!")
done

failed=()
for at in "${!bots[@]}"; do
  wait "${checks[$at]}" || failed+=("${bots[$at]}")
  cat "$work/${bots[$at]}/check.log"
done
[[ ${#failed[@]} -eq 0 ]] || { echo "failed: ${failed[*]}"; exit 1; }
echo "all good: ${bots[*]}"
