# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Caption delay in a simulated call, from the end of speech in the scene's file to the caption's arrival, and what got lost.

    delay.py <scenes phrases.jsonl> <scene>=<call.py's out.jsonl> ...

The phrases come from `bench` on a manifest of the scenes; run with an engine, only phrases with words count.
A phrase counts as captioned when a caption of the same speaker overlaps it.
The listener counts from when it joins, call.py from when speech begins; the most common gap between phrase starts lines them up.
"""

import collections
import json
import statistics
import sys

NEAR_MS = 60
LONGEST_GAP_MS = 8000


def rows(path):
    with open(path) as lines:
        return [json.loads(line) for line in lines]


def offset(captions, spoken):
    gaps = [caption["start_ms"] - phrase["start_ms"] for caption in captions for phrase in spoken[caption["identity"]]]
    gaps = [gap for gap in gaps if 0 <= gap < LONGEST_GAP_MS]
    common = max(gaps, key=lambda gap: sum(abs(other - gap) <= NEAR_MS for other in gaps))
    return statistics.median(gap for gap in gaps if abs(gap - common) <= NEAR_MS)


def captioned(phrase, captions, gap):
    return any(
        row["identity"] == phrase["identity"]
        and row["start_ms"] - gap < phrase["end_ms"]
        and phrase["start_ms"] < row["end_ms"] - gap
        for row in captions
    )


phrases = rows(sys.argv[1])
if any(phrase["text"] for phrase in phrases):
    phrases = [phrase for phrase in phrases if phrase["text"]]
print("| call | phrases spoken | captioned | captions | delay p50 / p95, s |\n|---|---|---|---|---|")
for pair in sys.argv[2:]:
    scene, path = pair.split("=", 1)
    spoken = collections.defaultdict(list)
    for phrase in phrases:
        folder, _, name = phrase["file"].partition("/")
        if folder == scene:
            identity = "speaker" + name.removesuffix(".wav")
            spoken[identity].append({**phrase, "identity": identity})
    captions = [row for row in rows(path) if row["type"] == "segment"]
    count = sum(map(len, spoken.values()))
    if not captions:
        print(f"| {scene} | {count} | 0 | 0 | - |")
        continue
    gap = offset(captions, spoken)
    delays = sorted(row["arrived_ms"] - row["end_ms"] + gap for row in captions)
    got = sum(captioned(phrase, captions, gap) for group in spoken.values() for phrase in group)
    middle, late = delays[len(delays) // 2] / 1000, delays[int(0.95 * len(delays))] / 1000
    print(f"| {scene} | {count} | {got / count:.0%} | {len(captions)} | {middle:.1f} / {late:.1f} |")
