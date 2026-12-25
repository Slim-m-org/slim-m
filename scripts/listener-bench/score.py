# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Scores result files against the manifest: `score.py <manifest.json> <results.jsonl>...`, one column per result file.

Word error rate per group (both sides through the Whisper English normaliser), words written for noise, and processor cost.
Commands are scored by the server's own parser; see docs/research/listener-benchmark-2026-12-24.md."""
import collections, json, sys
from pathlib import Path

import jiwer
from whisper_normalizer.english import EnglishTextNormalizer

clean = EnglishTextNormalizer()
clips = {c["file"]: c for c in json.loads(Path(sys.argv[1]).read_text())}


def table(path):
    rows = [json.loads(line) for line in Path(path).read_text().splitlines()]
    heard = collections.defaultdict(list)
    for row in rows:
        heard[row["file"]].append(row["text"])
    found = {}
    meeting = collections.Counter()
    said, wrote = collections.defaultdict(list), collections.defaultdict(list)
    for name, clip in clips.items():
        text = clean(" ".join(heard[name]))
        if clip["group"] == "nonspeech":
            found[f"words for {Path(name).name.split('.')[0]}, 3 min"] = len(text.split())
        elif clip["group"] == "meeting":
            # A headset also hears the others, so extra words are counted apart from missed and wrong ones.
            found_words = jiwer.process_words(clean(clip["text"]), text)
            meeting["spoken"] += found_words.hits + found_words.substitutions + found_words.deletions
            meeting["missed"] += found_words.substitutions + found_words.deletions
            meeting["extra"] += found_words.insertions
        elif "text" in clip:
            keys = [clip["group"]] + ([f"  {clip['condition']} {clip['snr']} dB"] if clip["snr"] else [])
            for key in [*keys, "all speech"]:
                said[key].append(clean(clip["text"]))
                wrote[key].append(text)
    for key, reference in said.items():
        found[f"WER {key}"] = f"{jiwer.wer(reference, wrote[key]):.1%}"
    if meeting["spoken"]:
        found["meeting, own words missed or wrong"] = f"{meeting['missed'] / meeting['spoken']:.1%}"
        found["meeting, extra words"] = f"{meeting['extra'] / meeting['spoken']:.1%}"
    seconds = sum(c["seconds"] for c in clips.values())
    phrase = sum(r["end_ms"] - r["start_ms"] for r in rows) / 60_000
    spent = sum(r["cpu_s"] for r in rows)
    wall = sorted(r["wall_s"] for r in rows)
    found |= {
        "phrases": len(rows),
        "cpu s per phrase": f"{spent / len(rows):.2f}",
        "cpu s per spoken minute": f"{spent / phrase:.1f}",
        "cpu s per minute of audio": f"{spent / seconds * 60:.1f}",
        "engine time p50 / p95, s": f"{wall[len(wall) // 2]:.2f} / {wall[int(len(wall) * 0.95)]:.2f}",
    }
    return found


columns = {Path(path).stem: table(path) for path in sys.argv[2:]}
print("| |", " | ".join(columns), "|")
print("|---|" + "---|" * len(columns))
for key in next(iter(columns.values())):
    print(f"| {key} |", " | ".join(str(column[key]) for column in columns.values()), "|")
