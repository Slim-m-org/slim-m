# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Builds the benchmark clips from the fetched sources: `corpus.py <sources> <out>`; every draw is seeded."""
import csv, io, json, os, random, subprocess, sys, tempfile, wave, zipfile
import xml.etree.ElementTree as xml
from pathlib import Path

import numpy as np

from phrases import NAMES, NEGATIVE, POSITIVE

RATE = 16_000
SRC, OUT = Path(sys.argv[1]), Path(sys.argv[2])
PIPER = os.environ["PIPER_BIN"]
VOICES = {name: voice for name, voice in (pair.split("=") for pair in os.environ["PIPER_VOICES"].split(","))}
MEETING_S = {"ES2004a": 600, "IS1009a": 600, "EN2002d": 600}
draw, rng = random.Random(24), np.random.default_rng(24)
clips = []


def decode(data, *effects):
    command = ["ffmpeg", "-v", "error", "-i", "pipe:0", *effects, "-ac", "1", "-ar", str(RATE), "-f", "s16le", "pipe:1"]
    raw = subprocess.run(command, input=data, capture_output=True, check=True).stdout
    return np.frombuffer(raw, dtype=np.int16).astype(np.float32)


def as_wav(pcm):
    held = io.BytesIO()
    with wave.open(held, "wb") as out:
        out.setnchannels(1), out.setsampwidth(2), out.setframerate(RATE)
        out.writeframes(np.clip(pcm, -32768, 32767).astype(np.int16).tobytes())
    return held.getvalue()


def through_opus(pcm):
    """What a call does to a voice: Opus at 32 kbit/s and back."""
    command = ["ffmpeg", "-v", "error", "-i", "pipe:0", "-ar", "48000", "-c:a", "libopus", "-b:a", "32k",
               "-application", "voip", "-f", "ogg", "pipe:1"]
    return decode(subprocess.run(command, input=as_wav(pcm), capture_output=True, check=True).stdout)


def level(pcm):
    loud = pcm[np.abs(pcm) > 200]
    return float(np.sqrt(np.mean(loud**2))) if len(loud) else 1.0


def at_dbfs(pcm, dbfs):
    return pcm * (32768 * 10 ** (dbfs / 20) / level(pcm))


def room(count):
    white = np.fft.rfft(rng.standard_normal(count))
    pink = np.fft.irfft(white / np.sqrt(np.maximum(np.arange(len(white)), 8)), count)
    return pink / pink.std()


def freedoom_sounds():
    with zipfile.ZipFile(SRC / "freedoom/freedoom-0.13.0.zip") as archive:
        wad = archive.read(next(n for n in archive.namelist() if n.endswith("freedoom2.wad")))
    count, directory = np.frombuffer(wad[4:12], "<i4")
    for n in range(count):
        at, size = np.frombuffer(wad[directory + n * 16 : directory + n * 16 + 8], "<i4")
        name = wad[directory + n * 16 + 8 : directory + n * 16 + 16].rstrip(b"\0")
        if name.startswith(b"DS") and size > 100 and wad[at : at + 2] == b"\x03\0":
            rate = int(np.frombuffer(wad[at + 2 : at + 4], "<u2")[0])
            pcm = (np.frombuffer(wad[at + 24 : at + size - 16], np.uint8).astype(np.float32) - 128) * 256
            yield np.interp(np.arange(0, len(pcm), rate / RATE), np.arange(len(pcm)), pcm)


def game(count):
    out, at = np.zeros(count, np.float32), 0
    while at < count:
        sound = draw.choice(GAME)[: count - at] * draw.uniform(0.3, 1)
        out[at : at + len(sound)] += sound
        at += int(draw.expovariate(3) * RATE) + 1
    return out / (level(out) + 1e-9)


def music(count):
    pcm = np.concatenate(MUSIC)
    start = draw.randrange(len(pcm) - 30 * RATE)
    return np.resize(np.roll(pcm, -start), count) / level(pcm)


NOISE = {"room": room, "game": game, "music": music}


def add(group, key, pcm, condition="clean", snr=None, lead=0.5, tail=1.0, **facts):
    pcm = np.concatenate([np.zeros(int(lead * RATE)), pcm, np.zeros(int(tail * RATE))]).astype(np.float32)
    bed = room(len(pcm)) * 8
    if condition in NOISE:
        bed = NOISE[condition](len(pcm)) * level(pcm) / 10 ** (snr / 20)
    path = OUT / group / f"{key}.{condition}{'' if snr is None else snr}.wav"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(as_wav(through_opus(pcm + bed)))
    prime = 0 if lead < 0.5 else 500
    clips.append({"file": str(path.relative_to(OUT)), "group": group, "condition": condition, "snr": snr,
                  "prime_ms": prime, "seconds": round(len(pcm) / RATE, 2), **facts})


def libri(split, speakers, each):
    chapters = {}
    with tempfile.TemporaryDirectory() as folder:
        subprocess.run(["tar", "-xzf", SRC / f"libri/{split}.tar.gz", "-C", folder], check=True)
        for path in sorted(Path(folder).rglob("*.trans.txt")):
            chapters.setdefault(path.parent.parent.name, []).append(path)
        for speaker in sorted(chapters)[:speakers]:
            lines = [(path, line) for path in chapters[speaker] for line in path.read_text().splitlines()]
            for path, line in draw.sample(lines, each):
                key, text = line.split(" ", 1)
                yield key, decode((path.parent / f"{key}.flac").read_bytes()), text


def speech():
    for split, group in (("test-clean", "read"), ("test-other", "read-hard")):
        for n, (key, pcm, text) in enumerate(libri(split, 30, 2)):
            if len(pcm) > 25 * RATE:
                continue
            voice = at_dbfs(pcm, draw.uniform(-30, -20))
            add(group, key, voice, text=text)
            condition, snr = [("room", 10), ("music", 10), ("game", 10), ("game", 5)][n % 4]
            add(f"{group}-noise", key, voice, condition, snr, text=text)
            if n % 2 == 0:
                add(f"{group}-soft", key, at_dbfs(pcm, -42), text=text)


def accents():
    for path in sorted((SRC / "slr83").glob("*.zip")):
        with zipfile.ZipFile(path) as archive:
            index = next(n for n in archive.namelist() if n.endswith("line_index.csv"))
            rows = list(csv.reader(io.StringIO(archive.read(index).decode()), skipinitialspace=True))
            wavs = {Path(n).stem: n for n in archive.namelist() if n.endswith(".wav")}
            for _, key, text in draw.sample(rows, 25):
                add("accent", key, at_dbfs(decode(archive.read(wavs[key])), -25), text=text, accent=path.stem)


def meetings():
    """Real people in a real meeting, each on their own headset microphone, which also hears the others."""
    with zipfile.ZipFile(SRC / "ami/ami_public_manual_1.6.2.zip") as archive:
        for meeting, seconds in MEETING_S.items():
            for mic, agent in enumerate("ABCD"):
                root = xml.fromstring(archive.read(f"words/{meeting}.{agent}.words.xml"))
                words = [(float(w.get("starttime")), w.text) for w in root.iter("w")
                         if w.get("starttime") and not w.get("punc") and w.text]
                text = " ".join(word for at, word in words if at < seconds - 1)
                pcm = decode((SRC / f"ami/{meeting}.Headset-{mic}.wav").read_bytes())[: seconds * RATE]
                add("meeting", f"{meeting}-{mic}", pcm, lead=0, tail=0, text=text, call=meeting)


def say(text, voice, speed):
    command = [PIPER, "-m", VOICES[voice], "--length-scale", str(speed), "-f", "/dev/stdout"]
    return at_dbfs(decode(subprocess.run(command, input=text.encode(), capture_output=True, check=True).stdout), -24)


def commands():
    conditions = [("clean", None), ("room", 10), ("music", 10), ("game", 10)]
    for voice in VOICES:
        for speed in (0.85, 1.0, 1.2):
            for key, parts, expect in POSITIVE:
                gap = np.zeros(int(1.2 * RATE))
                spoken = [say(part, voice, speed) for part in parts]
                pcm = np.concatenate([x for part in spoken for x in (part, gap)][:-1])
                for condition, snr in conditions:
                    add("command", f"{voice}{speed}-{key}", pcm, condition, snr, expect=expect, said=" ".join(parts))
        for n, text in enumerate(NEGATIVE):
            condition, snr = conditions[n % 4]
            add("ordinary", f"{voice}-{n}", say(text, voice, 1.0), condition, snr, expect="none", said=text)
        for n, name in enumerate(NAMES):
            act = ("kick", "timeout")[n % 2]
            add("name", f"{voice}-{name}", say(f"hey space, {act} {name}", voice, 1.0), expect=act, name=name)


def nonspeech():
    for name in ("room", "music", "game"):
        noise = NOISE[name](180 * RATE) * 32768 * 10 ** (-30 / 20)
        add("nonspeech", name, noise, lead=0, tail=0, text="")
    add("nonspeech", "silence", np.zeros(180 * RATE), lead=0, tail=0, text="")


GAME = list(freedoom_sounds())
MUSIC = [decode((SRC / "music" / name).read_bytes()) for name in ("star.ogg", "advance.ogg")]
for build in (speech, accents, meetings, commands, nonspeech):
    build()
    print(build.__name__, len(clips), flush=True)
(OUT / "manifest.json").write_text(json.dumps(clips, indent=1))
