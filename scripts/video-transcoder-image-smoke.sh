#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# video-transcoder-image-smoke.sh <image>: starts the real video transcoder as compose does and sends it a good video, a broken one and one too large.
# The clip is made with the image's own ffmpeg, so nothing is downloaded.
set -euo pipefail

image=$1
name="video-transcoder-smoke-$$"
secret=$(head -c 32 /dev/urandom | sha256sum | cut -c1-64)
dir=$(mktemp -d)
trap 'docker rm -fv "$name" >/dev/null 2>&1 || true; rm -rf "$dir"' EXIT
fail() { docker logs "$name" >&2 || true; echo "$*" >&2; exit 1; }

docker run --rm --network none --entrypoint ffmpeg "$image" -v error \
    -f lavfi -i testsrc2=s=1280x720:r=30 -frames:v 150 -c:v libx264 -preset ultrafast -crf 1 \
    -movflags frag_keyframe+empty_moov -f mp4 pipe:1 > "$dir/clip.mp4"

docker run -d --name "$name" -p 127.0.0.1::9600 --read-only --cap-drop ALL --security-opt no-new-privileges \
    --tmpfs /work:rw,noexec,nosuid,nodev,size=256m,uid=65532,gid=65532,mode=0700 --memory 1g --cpus 2 \
    -e VIDEO_TRANSCODER_SECRET="$secret" "$image" >/dev/null
address=$(docker port "$name" 9600/tcp | head -1)
ready=
for _ in $(seq 1 60); do
    if curl -fsS "http://$address/healthz" 2>/dev/null; then ready=1; break; fi
    [[ "$(docker inspect -f '{{.State.Running}}' "$name")" == true ]] || break
    sleep 1
done
[[ -n "$ready" ]] || fail "it did not start"

# ask <word> <file> [curl arguments]: sends a file and prints the status.
ask() {
    local word=$1 file=$2; shift 2
    curl -sS -o "$dir/answer" -w '%{http_code}' -H "Authorization: Bearer ${bearer:-$secret}" "$@" --data-binary @"$file" "http://$address/v1/$word"
}

[[ "$(bearer=wrong ask measure "$dir/clip.mp4")" == 401 ]] || fail "a wrong secret was let in"
[[ "$(ask measure "$dir/clip.mp4")" == 200 ]] || fail "it could not measure the clip"
echo "measured: $(cat "$dir/answer")"
[[ "$(ask shrink "$dir/clip.mp4" -D "$dir/headers")" == 200 ]] || fail "it could not make the clip smaller"
was=$(stat -c %s "$dir/clip.mp4") now=$(stat -c %s "$dir/answer")
echo "made: $was -> $now bytes"
(( now * 4 <= was * 3 )) || fail "less than a quarter went"
grep -qi "x-sha256: $(sha256sum < "$dir/answer" | cut -c1-64)" "$dir/headers" || fail "the digest is another one"
[[ "$(tail -c 8 "$dir/answer")" == slim-end ]] || fail "the end mark is missing"

# Pictures that stay for half a second at the end: 60 in 2 seconds, then 20 more until 11.5.
docker run --rm --network none --entrypoint sh "$image" -c "ffmpeg -v error \
    -f lavfi -i testsrc2=s=1280x720:r=30 -vf \"setpts='if(lt(N,60),N/30,2+(N-60)/2)/TB'\" -fps_mode passthrough -frames:v 80 \
    -c:v libx264 -preset ultrafast -crf 1 /tmp/clip.mp4 && cat /tmp/clip.mp4" > "$dir/slow-end.mp4"
[[ "$(ask shrink "$dir/slow-end.mp4")" == 200 ]] || fail "it could not make the clip with the slow end smaller"
lasts=$(docker run --rm -i --network none --entrypoint ffprobe "$image" -v error -show_entries format=duration -of csv=p=0 pipe:0 < "$dir/answer")
[[ "${lasts%%.*}" -ge 11 ]] || fail "the end of a video is cut off: $lasts seconds are left"

head -c $((was / 2)) /dev/urandom > "$dir/broken.mp4"
[[ "$(ask shrink "$dir/broken.mp4")" == 422 ]] || fail "a broken file was not refused"
status=$(curl -sS -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $secret" "http://$address/v1/ready?size=900000000")
[[ "$status" == 413 ]] || fail "a file without room was not refused: $status"
[[ "$(ask shrink "$dir/clip.mp4")" == 200 ]] || fail "it does not go on after a broken file"
left=$(docker exec "$name" ls /work)
[[ -z "$left" ]] || fail "it kept something: $left"
docker run --rm --network none --entrypoint sh "$image" -c 'ls /usr/share/source/* && test -s /usr/share/licenses/slimm-video-transcoder/Notice.txt' || fail "the source or the notice is missing"
