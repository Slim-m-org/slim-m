# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Caption delay in a simulated call: from the end of speech in the scene's file to the caption's arrival.

    delay.py <scenes phrases.jsonl> <scene>=<call.py's out.jsonl> ...

The phrases come from `bench none 1 <manifest of scenes>`.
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


phrases = rows(sys.argv[1])
print("| call | phrases spoken | captions | delay p50 / p95, s |\n|---|---|---|---|")
for pair in sys.argv[2:]:
    scene, path = pair.split("=", 1)
    spoken = collections.defaultdict(list)
    for phrase in phrases:
        folder, _, name = phrase["file"].partition("/")
        if folder == scene:
            spoken["speaker" + name.removesuffix(".wav")].append(phrase)
    captions = [row for row in rows(path) if row["type"] == "segment"]
    count = sum(map(len, spoken.values()))
    if not captions:
        print(f"| {scene} | {count} | 0 | - |")
        continue
    gap = offset(captions, spoken)
    delays = sorted(row["arrived_ms"] - row["end_ms"] + gap for row in captions)
    middle, late = delays[len(delays) // 2] / 1000, delays[int(0.95 * len(delays))] / 1000
    print(f"| {scene} | {count} | {len(captions)} | {middle:.1f} / {late:.1f} |")
