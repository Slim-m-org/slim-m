# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Plays recordings into a real LiveKit room, one participant per file, and acts as the server toward a real listener.

Writes one JSON line per caption with when it arrived; docs/research/listener-benchmark-2026-12-24.md says how to run it."""
import argparse, asyncio, datetime, json, os, time, wave

import numpy as np
from livekit import api, rtc
from websockets.asyncio.client import connect

RATE = 48_000
TICK = RATE // 100


def samples(path, seconds):
    with wave.open(path) as source:
        rate = source.getframerate()
        pcm = np.frombuffer(source.readframes(source.getnframes()), dtype=np.int16)
    pcm = pcm[: int(seconds * rate)]
    wanted = np.arange(0, len(pcm), rate / RATE)
    return np.interp(wanted, np.arange(len(pcm)), pcm).astype(np.int16) if len(pcm) else pcm


def token(room, identity, **grants):
    made = api.AccessToken(os.environ["LIVEKIT_KEY"], os.environ["LIVEKIT_SECRET"])
    made = made.with_identity(identity).with_ttl(datetime.timedelta(hours=2))
    return made.with_grants(api.VideoGrants(room_join=True, room=room, **grants)).to_jwt()


async def join(url, room, identity):
    joined = rtc.Room()
    await joined.connect(url, token(room, identity), rtc.RoomOptions(auto_subscribe=False))
    source = rtc.AudioSource(RATE, 1, queue_size_ms=200)
    track = rtc.LocalAudioTrack.create_audio_track("mic", source)
    options = rtc.TrackPublishOptions(source=rtc.TrackSource.SOURCE_MICROPHONE, dtx=False, red=True)
    await joined.local_participant.publish_track(track, options)
    return joined, source


async def speak(source, pcm, go, seconds):
    await go.wait()
    pcm = np.concatenate([pcm, np.zeros(max(0, int(seconds * RATE) - len(pcm)), dtype=np.int16)])
    for at in range(0, len(pcm) - TICK, TICK):
        await source.capture_frame(rtc.AudioFrame(pcm[at : at + TICK].tobytes(), RATE, 1, TICK))


async def collect(control, out, zero):
    async for raw in control:
        report = json.loads(raw)
        if report["type"] in ("segment", "partial", "ended"):
            report["arrived_ms"] = round((time.monotonic() - zero[0]) * 1000)
            out.write(json.dumps(report) + "\n")
            out.flush()


def arguments():
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("--livekit", required=True)
    args.add_argument("--listener", required=True)
    args.add_argument("--seconds", type=float, default=180)
    args.add_argument("--tail", type=float, default=25, help="seconds to wait for late captions")
    args.add_argument("--out", required=True)
    args.add_argument("wavs", nargs="+")
    return args.parse_args()


async def call(args, out):
    room = f"bench-{int(time.time())}"
    names = [f"speaker{n}" for n in range(len(args.wavs))]
    audio = [samples(path, args.seconds) for path in args.wavs]
    joined = [await join(args.livekit, room, name) for name in names]
    go, zero = asyncio.Event(), [time.monotonic()]
    headers = {"Authorization": f"Bearer {os.environ['LISTENER_SECRET']}"}
    async with connect(args.listener, additional_headers=headers, ping_interval=2) as control:
        grants = {"can_publish": False, "can_publish_data": False, "hidden": True}
        hidden = token(room, "listener-bench", **grants)
        start = {"v": 1, "type": "start", "session": room, "livekit_url": args.livekit,
                 "token": hidden, "include": names, "language": "en"}
        await control.send(json.dumps(start))
        report = await control.recv()
        while json.loads(report)["type"] != "started":
            report = await control.recv()
        await asyncio.sleep(2)
        reader = asyncio.create_task(collect(control, out, zero))
        zero[0] = time.monotonic()
        print("start", time.time(), flush=True)
        go.set()
        await asyncio.gather(*(speak(source, pcm, go, args.seconds)
                               for (_, source), pcm in zip(joined, audio)))
        print("end", time.time(), flush=True)
        await asyncio.sleep(args.tail)
        await control.send(json.dumps({"v": 1, "type": "stop", "session": room}))
        await asyncio.sleep(1)
        reader.cancel()
    for left, _ in joined:
        await left.disconnect()


options = arguments()
with open(options.out, "w") as captions:
    asyncio.run(call(options, captions))
