# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Builds the calls the load test plays: `scenes.py <corpus dir> <out> <seconds>`, one folder per scene, one file per person.

People talk in turn or all at once with read sentences; the meeting scenes are AMI's own per-person microphones."""
import json, random, sys, wave
from pathlib import Path

import numpy as np

RATE = 16_000
CORPUS, OUT, SECONDS = Path(sys.argv[1]), Path(sys.argv[2]), int(sys.argv[3])
clips = json.loads((CORPUS / "manifest.json").read_text())
draw, rng = random.Random(5), np.random.default_rng(5)
LENGTH = SECONDS * RATE


def read(clip):
    with wave.open(str(CORPUS / clip["file"])) as source:
        return np.frombuffer(source.readframes(source.getnframes()), np.int16)


def write(scene, people):
    folder = OUT / scene
    folder.mkdir(parents=True, exist_ok=True)
    for n, pcm in enumerate(people):
        with wave.open(str(folder / f"{n}.wav"), "wb") as out:
            out.setnchannels(1), out.setsampwidth(2), out.setframerate(RATE)
            out.writeframes(pcm[:LENGTH].astype(np.int16).tobytes())


def hush():
    return rng.normal(0, 8, LENGTH)


speech = [c for c in clips if c["group"] in ("read", "read-hard", "accent")]
for count in (1, 2, 5, 10):
    turns, at = [hush() for _ in range(count)], 0
    while at < LENGTH:
        pcm = read(draw.choice(speech))[: LENGTH - at]
        turns[draw.randrange(count)][at : at + len(pcm)] += pcm
        at += len(pcm)
    write(f"turns{count}", turns)
    if count > 1:
        write(f"once{count}", [np.concatenate([read(draw.choice(speech)) for _ in range(SECONDS // 2)]) for _ in range(count)])
write("silence5", [hush() for _ in range(5)])
noise = {Path(c["file"]).name.split(".")[0]: read(c) for c in clips if c["group"] == "nonspeech"}
for kind in ("music", "game", "room"):
    write(f"{kind}5", [np.resize(np.roll(noise[kind], n * 9 * RATE), LENGTH) * 0.5 if n < 2 else hush() for n in range(5)])
meeting = [read(c) for c in clips if c["group"] == "meeting"]
write("meeting4", meeting[8:12])
write("meeting5", meeting[8:12] + meeting[0:1])
write("meeting10", meeting[8:12] + meeting[0:4] + meeting[4:6])
