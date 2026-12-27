#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#
# Follows the self-hosting guide on one distribution, in a throwaway virtual machine:
# install Docker, start this checkout's compose files, first account, a message,
# restart, backup, restore drill. Calls are only checked as far as LiveKit being healthy.
#
#   scripts/distro-check.sh <cloud image> <its user> <server version> '<install command>'
#   scripts/distro-check.sh debian-13-genericcloud-amd64.qcow2 debian 0.133.0 \
#     'sudo apt update && sudo apt install -y docker.io docker-compose git'
#
# Needs qemu with KVM, xorriso, curl and python3. Ports are on localhost only, and the
# image is never written to. See deploy/README.md, Which distributions.
set -euo pipefail

image="$(realpath "${1:?cloud image}")"
user="${2:?user of the image}"
version="${3:?server version}"
install="${4:?install command}"
repo="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
ssh_port="${SSH_PORT:-2222}"
https_port="${HTTPS_PORT:-8443}"
work="$(mktemp -d "${TMPDIR:-/tmp}/slimm-distro.XXXXXX")"
name=chat.slimm.internal
vm=""

cleanup() {
  [[ -z "$vm" ]] || { kill "$vm" 2>/dev/null && wait "$vm" 2>/dev/null; } || true
  rm -rf "$work"
}
trap cleanup EXIT

step() { printf '\n== %s\n' "$*"; }
ssh_options=(-F /dev/null -q -i "$work/key" -o StrictHostKeyChecking=no
  -o UserKnownHostsFile=/dev/null -o IdentitiesOnly=yes -o ConnectTimeout=5)
guest() {
  local command="$1"
  ssh "${ssh_options[@]}" -p "$ssh_port" "$user@127.0.0.1" "bash -lc $(printf '%q' "$command")"
}
outside() {
  local path="$1"
  shift
  curl -fsS --max-time 20 --cacert "$work/root.crt" \
    --connect-to "$name:443:127.0.0.1:$https_port" "$@" "https://$name$path"
}
retry() {
  local tries="$1"
  shift
  for _ in $(seq "$tries"); do "$@" >/dev/null 2>&1 && return 0; sleep 3; done
  echo "gave up waiting for: $*" >&2
  return 1
}
json() {
  local expression="$1"
  python3 -c "import json,sys; d=json.load(sys.stdin); print($expression)"
}

step "boot $(basename "$image")"
ssh-keygen -q -t ed25519 -N '' -f "$work/key"
mkdir "$work/seed"
printf 'instance-id: check\nlocal-hostname: distro-check\n' >"$work/seed/meta-data"
printf '#cloud-config\ndisable_root: false\nssh_authorized_keys: ["%s"]\n' "$(cat "$work/key.pub")" >"$work/seed/user-data"
xorriso -as mkisofs -quiet -o "$work/seed.iso" -V cidata -J -r "$work/seed" 2>/dev/null
qemu-img create -q -f qcow2 -b "$image" -F qcow2 "$work/disk.qcow2" 20G
qemu-system-x86_64 -machine q35,accel=kvm -cpu host -smp 2 -m 2560 -display none -monitor none \
  -serial "file:$work/console.log" \
  -drive "file=$work/disk.qcow2,if=virtio,cache=unsafe" \
  -drive "file=$work/seed.iso,if=virtio,format=raw,readonly=on" \
  -netdev "user,id=n0,ipv6=off,hostfwd=tcp:127.0.0.1:$ssh_port-:22,hostfwd=tcp:127.0.0.1:$https_port-:443" \
  -device virtio-net-pci,netdev=n0 &
vm=$!
retry 60 guest true
# shellcheck disable=SC2016 # expands in the guest
guest '. /etc/os-release; echo "$PRETTY_NAME, kernel $(uname -r), SELinux $(cat /sys/fs/selinux/enforce 2>/dev/null || echo none)"'

step "install Docker"
# shellcheck disable=SC2016 # expands in the guest
guest "$install"' && sudo systemctl enable --now docker && sudo usermod -aG docker $USER'
guest 'docker version --format "Docker {{.Server.Version}}"; docker compose version'

step "start the stack from this checkout"
git -C "$repo" archive --prefix=slim-m/ HEAD docker-compose.yml docker-compose.voice.yml deploy scripts | guest 'tar x'
guest "cd slim-m && cp deploy/.env.example .env && cat >>.env <<EOF
SLIMM_VERSION=$version
SLIMM_API_DOMAIN=$name
COMPOSE_FILE=docker-compose.yml:docker-compose.voice.yml
LIVEKIT_DOMAIN=calls.slimm.internal
LIVEKIT_API_KEY=APIcheck
LIVEKIT_API_SECRET=$(openssl rand -hex 32)
COMPOSE_PROFILES=backup
SLIMM_BACKUP_DIR=/srv/slimm-backups
EOF
sudo mkdir -p /srv/slimm-backups && docker compose up -d --quiet-pull"
# shellcheck disable=SC2016 # expands in the guest
all_healthy='cd slim-m && for s in server web caddy livekit; do docker compose ps $s | grep -q "(healthy)" || exit 1; done'
retry 60 guest "$all_healthy" || { guest 'cd slim-m && docker compose ps -a && docker compose logs --tail 20'; exit 1; }
guest 'cd slim-m && docker compose exec -T caddy cat /data/caddy/pki/authorities/local/root.crt' >"$work/root.crt"

step "first account and a message, from outside"
secret="$(openssl rand -hex 16)"
login="\"username\":\"owner\",\"password\":\"$secret\",\"device_name\":\"check\""
token="$(outside /auth/register --json "{$login,\"display_name\":\"Owner\"}" | json 'd["access_token"]')"
channel="$(outside /channels -H "Authorization: Bearer $token" | json 'next(c["id"] for c in d if c["kind"]=="text")')"
message="$(python3 -c 'import os,time; b=bytearray(time.time_ns().__floordiv__(10**6).to_bytes(6,"big")+os.urandom(10)); b[6]=b[6]&15|112; b[8]=b[8]&63|128; print(__import__("uuid").UUID(bytes=bytes(b)))')"
outside "/channels/$channel/messages" -H "Authorization: Bearer $token" --json "{\"id\":\"$message\",\"content\":\"kept\"}" >/dev/null

step "restart, then everything comes back by itself"
before="$(guest 'cat /proc/sys/kernel/random/boot_id')"
guest 'sudo systemctl reboot' || true
rebooted() { local now; now="$(guest 'cat /proc/sys/kernel/random/boot_id')" && [[ "$now" != "$before" ]]; }
retry 60 rebooted
retry 60 guest "$all_healthy"
token="$(outside /auth/login --json "{$login}" | json 'd["access_token"]')"
outside "/channels/$channel/messages" -H "Authorization: Bearer $token" | json '[m["content"] for m in d]' | grep kept

step "backup and restore drill"
guest 'cd slim-m && docker compose run --rm --no-deps backup python3 /scripts/backup.py \
  --backup-root /backup --database-path /data/slimm.db --media-dir /data/media --modules-dir /data/modules >/dev/null &&
docker compose run --rm --no-deps backup python3 /scripts/restore-drill.py --backup-root /backup' | tail -n 3

step "passed"
