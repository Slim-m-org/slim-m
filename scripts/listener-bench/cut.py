# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Cuts the corpus with a voice detector instead of the shipped endpointer: `cut.py <vad.onnx> <manifest> <out.jsonl> <cuts dir>`.

The rows match those of `bench`, so engine.py and score.py run on either cut."""
import json, os, sys, wave
from pathlib import Path

import numpy as np
import sherpa_onnx as so

RATE = 16_000
model, manifest, out, cuts = sys.argv[1], Path(sys.argv[2]), sys.argv[3], Path(sys.argv[4])
config = so.VadModelConfig()
config.silero_vad.model = model
config.silero_vad.threshold = 0.5
config.silero_vad.min_silence_duration = 0.6
config.silero_vad.min_speech_duration = 0.25
config.silero_vad.max_speech_duration = 15
config.sample_rate = RATE
LEAD = int(0.2 * RATE)
cuts.mkdir(parents=True, exist_ok=True)
heard = 0
with open(out, "w") as rows:
    for clip in json.loads(manifest.read_text()):
        vad = so.VoiceActivityDetector(config, buffer_size_in_seconds=60)
        with wave.open(str(manifest.parent / clip["file"])) as source:
            pcm = np.frombuffer(source.readframes(source.getnframes()), np.int16)
        heard += len(pcm) / RATE
        found = []
        for at in range(0, len(pcm), 512):
            vad.accept_waveform(pcm[at : at + 512].astype(np.float32) / 32768)
            while not vad.empty():
                found.append((vad.front.start, len(vad.front.samples)))
                vad.pop()
        vad.flush()
        while not vad.empty():
            found.append((vad.front.start, len(vad.front.samples)))
            vad.pop()
        for n, (start, count) in enumerate(found):
            start = max(0, start - LEAD)
            with wave.open(str(cuts / f"{clip['file'].replace('/', '_')}.{n}.wav"), "wb") as sink:
                sink.setnchannels(1), sink.setsampwidth(2), sink.setframerate(RATE)
                sink.writeframes(pcm[start : start + count + LEAD].tobytes())
            end = (start + count + LEAD) * 1000 // RATE
            rows.write(json.dumps({"file": clip["file"], "n": n, "text": "", "start_ms": start * 1000 // RATE,
                                   "end_ms": end, "voiced_end_ms": end, "wall_s": 0, "cpu_s": 0}) + "\n")
print(f"voice detection: {sum(os.times()[:2]) / heard * 60:.2f} cpu s per minute of audio")
