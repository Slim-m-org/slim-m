# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Runs a sherpa-onnx model over the phrases `bench` cut: `engine.py <kind> <model dir> <threads> <phrases.jsonl> <cuts> <out>`.

HINTS names a file of words to listen for, one per line, HINT_SCORE how hard. The rows match those of `bench`, so score.py compares engines on exactly the same sound."""
import json, os, sys, time, wave
from pathlib import Path

import numpy as np
import sherpa_onnx as so

RATE = 16_000
TOKENS = "tokens.txt"


def one(folder, *parts):
    return str(next(p for part in parts for p in sorted(Path(folder).glob(part))))


def transducer(folder):
    return {"encoder": one(folder, "encoder*.int8.onnx", "encoder*.onnx"),
            "decoder": one(folder, "decoder*.int8.onnx", "decoder*.onnx"),
            "joiner": one(folder, "joiner*.int8.onnx", "joiner*.onnx"),
            "tokens": one(folder, TOKENS)}


def load(kind, folder, threads):
    if kind == "nemo":
        hints = {}
        if os.environ.get("HINTS"):
            hints = {"decoding_method": "modified_beam_search", "hotwords_file": os.environ["HINTS"],
                     "hotwords_score": float(os.environ.get("HINT_SCORE", "1.5")),
                     "modeling_unit": "bpe", "bpe_vocab": one(folder, "bpe.vocab")}
        return so.OfflineRecognizer.from_transducer(
            **transducer(folder), model_type="nemo_transducer", num_threads=threads, **hints)
    if kind == "ctc":
        return so.OfflineRecognizer.from_nemo_ctc(one(folder, "model*.onnx"), one(folder, TOKENS), num_threads=threads)
    if kind == "moonshine":
        return so.OfflineRecognizer.from_moonshine_v2(
            encoder=one(folder, "encoder*"), decoder=one(folder, "decoder*"), tokens=one(folder, TOKENS), num_threads=threads)
    if kind == "whisper":
        return so.OfflineRecognizer.from_whisper(
            encoder=one(folder, "*encoder*.int8.onnx"), decoder=one(folder, "*decoder*.int8.onnx"),
            tokens=one(folder, "*tokens.txt"), language="en", num_threads=threads)
    if kind == "stream":
        return so.OnlineRecognizer.from_transducer(**transducer(folder), num_threads=threads)
    raise SystemExit(f"unknown kind {kind}")


def read(path):
    with wave.open(str(path)) as source:
        return np.frombuffer(source.readframes(source.getnframes()), np.int16).astype(np.float32) / 32768


def offline(engine, pcm):
    stream = engine.create_stream()
    stream.accept_waveform(RATE, pcm)
    engine.decode_stream(stream)
    return stream.result.text, None


def online(engine, pcm):
    """Fed in tenths of a second, as a call delivers it; also says after how much sound the first words came."""
    stream, first = engine.create_stream(), None
    pcm = np.concatenate([pcm, np.zeros(int(RATE * 0.7), np.float32)])
    for at in range(0, len(pcm), RATE // 10):
        stream.accept_waveform(RATE, pcm[at : at + RATE // 10])
        while engine.is_ready(stream):
            engine.decode_stream(stream)
        if first is None and engine.get_result(stream).strip():
            first = (at + RATE // 10) / RATE
    stream.input_finished()
    while engine.is_ready(stream):
        engine.decode_stream(stream)
    return engine.get_result(stream), first


def growing(engine, pcm):
    """Live captions from a model that cannot stream: the phrase so far, decoded again after every second of it."""
    first = None
    for end in range(RATE, len(pcm), RATE):
        if offline(engine, pcm[:end])[0].strip() and first is None:
            first = end / RATE
    return offline(engine, pcm)[0], first


kind, folder, threads, phrases, cuts, out = sys.argv[1:]
again = kind.endswith("-live")
engine = load(kind.removesuffix("-live"), folder, int(threads))
run = online if kind == "stream" else offline
if again:
    run = growing
run(engine, np.zeros(RATE, np.float32))
with open(out, "w") as rows:
    for line in Path(phrases).read_text().splitlines():
        row = json.loads(line)
        pcm = read(Path(cuts) / f"{row['file'].replace('/', '_')}.{row['n']}.wav")
        wall, cpu = time.perf_counter(), sum(os.times()[:2])
        text, first = run(engine, pcm)
        row |= {"text": text.strip(), "first_s": first, "wall_s": time.perf_counter() - wall, "cpu_s": sum(os.times()[:2]) - cpu}
        rows.write(json.dumps(row) + "\n")
peak = next(l for l in Path("/proc/self/status").read_text().splitlines() if l.startswith("VmHWM"))
print(out, "peak", int(peak.split()[1]) // 1024, "MB")
