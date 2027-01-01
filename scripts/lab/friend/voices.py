# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Known voices and what of them arrives. `say` makes a spoken sentence nobody else says, `table` lays mouths over ears.

Speech and not a tone, because the app's noise remover is meant to take tones away.
"""
import json
import random
import shutil
import subprocess
import sys
from pathlib import Path

import numpy as np

WORDS = "river candle seven marble garden wooden yellow thunder pocket window silver butter doctor ladder monkey paper island hammer orange winter bottle rocket planet dinner".split()
KINDS = ["en+m3", "en+f2", "en+m7", "en+f4"]
MAC_KINDS = ["Daniel", "Samantha", "Fred", "Karen"]
HOP, FRAME, BANDS = 160, 400, 24
CLEAR = 0.55  # The match a sentence needs to be clear; under it, it is looked for squeezed and at other rates.


def say(path, seed, kind):
    pick = random.Random(seed)
    sentence = " ".join(pick.choices(WORDS, k=8))
    if sys.platform == "darwin":
        known = subprocess.run(["say", "-v", "?"], capture_output=True, text=True).stdout
        voice = [name for name in MAC_KINDS if name + " " in known]
        named = ["-v", voice[kind % len(voice)]] if voice else []
        subprocess.run(["say", *named, "-r", "165", "-o", path, "--file-format=WAVE", "--data-format=LEI16@48000", sentence], check=True, timeout=60)
    else:
        subprocess.run(["espeak-ng", "-v", KINDS[kind % len(KINDS)], "-s", "150", "-a", "120", "-w", path, sentence], check=True)


def spectrum(samples):
    count = max(0, (len(samples) - FRAME) // HOP + 1)
    frames = np.lib.stride_tricks.sliding_window_view(samples, FRAME)[::HOP][:count] * np.hanning(FRAME)
    power = np.abs(np.fft.rfft(frames, 512)) ** 2
    edges = np.geomspace(4, 200, BANDS + 1).astype(int)  # 125 Hz to 6.2 kHz
    return np.stack([power[:, a:max(b, a + 1)].mean(1) for a, b in zip(edges, edges[1:])], 1)


def load(folder, name):
    facts = json.loads((folder / "sound.json").read_text())
    samples = np.fromfile(folder / f"{name}.s16", "<i2").astype(np.float32) / 32768
    return samples, facts["starts"][name], facts["rate"]


def phrases(samples, rate):
    """Where somebody speaks: louder than silence, pauses under 0.6 s belong to the phrase."""
    level = np.sqrt(np.convolve(samples ** 2, np.ones(400) / 400, "same"))[::160]
    loud = np.flatnonzero(level > 0.003)
    if not len(loud):
        return []
    parts = np.split(loud, np.flatnonzero(np.diff(loud) > 60) + 1)
    return [(p[0] * 160 / rate, p[-1] * 160 / rate) for p in parts if p[-1] - p[0] > 100]


def normal(spec):
    shape = np.log(spec + 1e-7)
    return (shape - shape.mean(0)) / (shape.std(0) + 1e-3)


def by_pieces(clip, around, size=100, latest=400):
    """How well the seconds of a sentence are found one by one: a hole in the middle shifts the rest and spoils only the score of the whole.
    Tried out: 0.91 to 0.98 with a hole of 150 ms, at most 0.39 for another sentence."""
    if len(clip) < size or len(around) < size:
        return 0.0
    best = []
    for at in range(0, len(clip) - size + 1, size):
        want = normal(clip[at:at + size])
        best.append(max(((want * normal(around[i:i + size])).mean() for i in range(at, min(len(around) - size, at + latest) + 1)), default=0))
    return float(np.median(best))


SQUEEZED = np.arange(0.8, 0.9951, 0.005)  # Lengths as shares of what was said, here and below.
RATES = (*np.arange(0.85, 0.981, 0.01), *np.arange(1.02, 1.151, 0.01), 44100 / 48000, 48000 / 44100)
# Tried on recorded runs: a sentence squeezed or played wrong reaches 0.82 or more, a truly lost one stays under 0.4.
FOUND, BETTER = 0.75, 0.08


def scores(want, around):
    """How well `want` matches at every place in `around`; empty when it does not fit."""
    if len(around) < len(want):
        return np.zeros(0)
    windows = np.lib.stride_tricks.sliding_window_view(around, want.shape)[:, 0]
    shape = np.log(windows + 1e-7)
    shape = (shape - shape.mean(1, keepdims=True)) / (shape.std(1, keepdims=True) + 1e-3)
    return (normal(want) * shape).mean((1, 2))


def squeeze(spec, long):
    """Shorter in time with every frame's tones as they were, which is what a call does to catch up."""
    at = np.arange(0, len(spec) - 1, 1 / long)
    return np.stack([np.interp(at, np.arange(len(spec)), band) for band in spec.T], 1)


def resample(samples, long):
    """Shorter or longer with the pitch moving along, which is what a wrong sample rate does."""
    return spectrum(np.interp(np.arange(0, len(samples), 1 / long), np.arange(len(samples)), samples))


def changed(samples, around, plain):
    """("caught up" or "wrong rate", length share, its spectrum) for a sentence that matches much better that way than as it is; else None."""
    ways = {"caught up": (SQUEEZED, lambda long, clip=spectrum(samples): squeeze(clip, long)), "wrong rate": (RATES, lambda long: resample(samples, long))}
    best = (max(FOUND, plain + BETTER), None)
    for way, (shares, made) in ways.items():
        for long in shares:
            want = made(long)
            if (score := scores(want, around).max(initial=0)) > best[0]:
                best = (float(score), (way, round(float(long), 3), want))
    return best[1]


def compare(mouth, ears, latest=4.0):
    said, said_at, rate = mouth
    heard, heard_at, _ = ears
    results = []
    for begin, end in phrases(said, rate):
        clip = spectrum(said[int(begin * rate):int(end * rate)])
        first = said_at + begin - 0.5 - heard_at
        area = heard[max(0, int(first * rate)):max(0, int((first + end - begin + latest) * rate))]
        around = spectrum(area) if len(area) > FRAME else np.zeros((0, BANDS))
        if len(around) <= len(clip):
            results.append({"t": said_at + begin, "long": end - begin, "heard": False, "why": "no recording"})
            continue
        found = scores(clip, around)
        how = changed(said[int(begin * rate):int(end * rate)], around, found.max()) if found.max() < CLEAR else None
        if how:
            clip = how[2]  # Delay and gaps are measured where the sentence really is.
            found = scores(clip, around)
        best = int(found.argmax())
        got = around[best:best + len(clip)].sum(1)
        loud = clip.sum(1) > np.percentile(clip.sum(1), 90) * 0.02
        missing = loud & (got < max(np.percentile(got, 90) * 1e-4, 1e-6))
        runs, run = [], 0
        for lost in [*missing, False]:
            if lost:
                run += 1
            elif run:
                runs.append(run * 10)
                run = 0
        gaps = [r for r in runs if r >= 60]
        pieces = by_pieces(clip, around)
        results.append({"t": round(said_at + begin, 3), "long": round(end - begin, 2), "heard": bool(how or found[best] > 0.45 or pieces > 0.6), "score": round(float(found[best]), 3), "pieces": round(pieces, 2),
                        "delay_ms": round((max(0, int(first * rate)) / rate + best * HOP / rate + heard_at - said_at - begin) * 1000),
                        "missing_ms": int(missing.sum() * 10), "gaps_ms": gaps, "level_db": round(float(10 * np.log10((got.mean() + 1e-12) / (clip.sum(1).mean() + 1e-12))), 1)})
        if how:
            results[-1].update({"faster_pct": round((1 / how[1] - 1) * 100)} if how[0] == "caught up" else {"wrong_rate": how[1]})
    return results


def pack(folder):
    """Turns the raw recordings into small Opus files, for a person to listen to."""
    if not shutil.which("ffmpeg"):
        return
    for raw in folder.glob("*.s16"):
        subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-f", "s16le", "-ar", "16000", "-ac", "1", "-i", raw, "-c:a", "libopus", "-b:a", "20k", raw.with_suffix(".opus")], check=True)
        raw.unlink()


def table(run, names, part):
    """For every pair who of whom heard what in one part of the run, with delay and gaps, and how much each recording lacks."""
    folder = {name: Path(run) / name / "sound" / part for name in names}
    told = {f"{a}>{b}": compare(load(folder[a], "mouth"), load(folder[b], "ears")) for a in names for b in names if a != b}
    told["recording_missing_s"] = {n: json.loads((folder[n] / "sound.json").read_text())["missing_s"] for n in names}
    return told


if __name__ == "__main__":
    say(sys.argv[1], sys.argv[2], int(sys.argv[3]))
