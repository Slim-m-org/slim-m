# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Microphone to loudspeaker delay from one recording of both, taken by desktop_latency_probe.c on one clock."""
import struct

import numpy as np

RATE = 48000
HEADER = struct.Struct("<qi")
MAX_DELAY_MS = 1200
MIN_MATCH = 0.5
FRAME = RATE // 50


def read_probe(path):
    """The microphone and loudspeaker samples of a probe file, and how many cycles the recorder itself missed."""
    with open(path, "rb") as fh:
        raw = fh.read()
    at, expected, missed, mic, spk = 0, None, 0, [], []
    while at + HEADER.size <= len(raw):
        position, count = HEADER.unpack_from(raw, at)
        at += HEADER.size
        if at + 8 * count > len(raw):
            break
        missed += expected is not None and position != expected
        expected = position + count
        mic.append(np.frombuffer(raw, "<f4", count, at))
        spk.append(np.frombuffer(raw, "<f4", count, at + 4 * count))
        at += 8 * count
    empty = np.zeros(0, np.float32)
    return (np.concatenate(mic or [empty]), np.concatenate(spk or [empty]), missed)


def _speech_band(samples, low=300, high=4000):
    spectrum = np.fft.rfft(samples)
    freq = np.fft.rfftfreq(len(samples), 1 / RATE)
    spectrum[(freq < low) | (freq > high)] = 0
    return np.fft.irfft(spectrum, len(samples))


def _best_match(said, heard, lags):
    """The lag at which `said` fits `heard` best, and the normalised correlation there."""
    size = 1 << int(np.ceil(np.log2(len(heard) + len(said))))
    product = np.fft.rfft(heard, size) * np.conj(np.fft.rfft(said, size))
    corr = np.fft.irfft(product, size)[:lags]
    energy = np.concatenate([[0], np.cumsum(heard.astype(np.float64) ** 2)])
    norm = np.sqrt((energy[len(said):len(said) + lags] - energy[:lags]) * np.dot(said, said)) + 1e-9
    score = np.abs(corr[:len(norm)] / norm)
    best = int(np.argmax(score))
    return best, float(score[best])


def _dropped(said, heard):
    """Per 20 ms frame of clear speech: whether it came out more than 20 dB under its share."""
    level_in, level_out = (np.sqrt((x[:RATE].reshape(-1, FRAME) ** 2).mean(1)) for x in (said, heard))
    clear = level_in > 0.25 * level_in.max()
    gain = level_out[clear] / level_in[clear]
    return gain < 0.1 * np.median(gain)


def analyze(mic, spk, skip_s=5):
    """Delay in ms over one second windows of speech, and the share of its frames that never came out."""
    if len(mic) < (skip_s + 3) * RATE:
        return {"n": 0}
    lags = MAX_DELAY_MS * RATE // 1000
    said, heard = _speech_band(mic), _speech_band(spk)
    loud = 0.5 * np.sqrt(np.mean(said ** 2))
    delays, dropped = [], []
    for start in range(skip_s * RATE, len(said) - RATE - lags, RATE // 2):
        window = said[start:start + RATE]
        if np.sqrt(np.mean(window ** 2)) <= loud:
            continue
        lag, score = _best_match(window, heard[start:start + RATE + lags], lags)
        if score < MIN_MATCH:
            continue
        delays.append(lag * 1000 / RATE)
        dropped.extend(_dropped(window, heard[start + lag:start + lag + RATE]))
    if not delays:
        return {"n": 0}
    low, middle, high = np.percentile(delays, [10, 50, 90])
    return {"n": len(delays), "median_ms": round(float(middle), 1), "p10_ms": round(float(low), 1),
            "p90_ms": round(float(high), 1), "dropped_pct": round(100 * float(np.mean(dropped)), 2)}
