#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# Usage: image-needed.sh <output-key> <job-name> <current-sha> <pathspec>...
# Writes <output-key>=true when a pathspec moved since the commit the published image was built from.
# Never writes false: the paths filter beside it owns that answer, and an unknown base leaves it the only voice.
#
# With GHCR_PACKAGE set (an image main-builds rarely builds), the base is the sha-<commit> tag on the
# version holding :latest, which stays true however far back the last build is. An answer it cannot
# give falls through to the newest main-builds run whose <job-name> succeeded. With NEEDED_IF_UNKNOWN=1
# a base neither source can name counts as needed, because a rarely built image has no recent run to find.
set -euo pipefail

key="${1:?usage: image-needed.sh <output-key> <job-name> <current-sha> <pathspec>...}"
job="${2:?job name missing}"
current_sha="${3:?current sha missing}"
shift 3
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

report_needed() {
  echo "$key=true" >> "${GITHUB_OUTPUT:-/dev/stdout}"
}

# Commits tagged sha-<commit> on the GHCR version that holds :latest.
ghcr_commits() {
  local owner="${GITHUB_REPOSITORY_OWNER,,}" raw scope
  for scope in orgs users; do
    if raw=$(gh api --paginate "$scope/$owner/packages/container/$GHCR_PACKAGE/versions" \
      --jq '.[] | select(.metadata.container.tags | index("latest")) | .metadata.container.tags[]' 2>/dev/null); then
      printf '%s\n' "$raw" | sed -n 's/^sha-\([0-9a-f]\{40\}\)$/\1/p'
      return 0
    fi
  done
  return 1
}

history_commit() {
  local runs detailed one id
  runs=$(gh run list --workflow main-builds.yml --branch main \
    --limit 25 --json databaseId 2>/dev/null || echo '[]')
  detailed='[]'
  for id in $(jq -r '.[].databaseId' <<<"$runs"); do
    one=$(gh run view "$id" --json headSha,jobs 2>/dev/null || echo 'null')
    detailed=$(jq -c --argjson r "$one" '. + [$r]' <<<"$detailed")
  done
  jq -c 'map(select(. != null))' <<<"$detailed" \
    | python3 "$here/lib/server_image_base.py" "$current_sha" "$job"
}

reachable() {
  git fetch --quiet origin "$1" 2>/dev/null || true
  git cat-file -e "${1}^{commit}" 2>/dev/null
}

bases=""
if [[ -n "${GHCR_PACKAGE:-}" ]]; then
  bases=$(ghcr_commits || true)
fi
if [[ -z "$bases" ]]; then
  bases=$(history_commit)
fi

if [[ -z "$bases" ]]; then
  if [[ "${NEEDED_IF_UNKNOWN:-}" == 1 ]]; then
    echo "no published $job found; building it"
    report_needed
  else
    echo "no published $job in recent history; the push diff decides alone"
  fi
  exit 0
fi

moved=""
checked=0
for base in $bases; do
  if ! reachable "$base"; then
    echo "published commit $base is unreachable; skipping it"
    continue
  fi
  checked=$((checked + 1))
  if [[ -n "$(git diff --name-only "$base"..HEAD -- "$@")" ]]; then
    echo "$job inputs moved since $base, which is the commit latest holds"
    moved=1
  else
    echo "$job inputs unchanged since $base"
  fi
done

if [[ -n "$moved" ]]; then
  report_needed
elif [[ "$checked" -eq 0 ]]; then
  echo "no published commit is reachable; the push diff decides alone"
fi
