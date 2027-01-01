#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""How late two browser friends hear each other after one of them was cut off, and what the receivers say of it every second.

    delay_after_cut.py BUILT OUT [--cases silent:20,link:20]
Each case is a new call. A sentence each way every 10 s, before the cut and for 90 s after it. OUT/<case>.json holds all.
"""
import argparse
import json
import sys
import time
from pathlib import Path

from slimlab import acts, media
from slimlab.friend import Friend, FriendError
from slimlab.native import Space
from slimlab.recorder import Recorder

import voices

EVERY_S, AFTER = 10, [1 + 10 * n for n in range(10)]


def live(friends, until, stats, due=()):
    """Passes the time until `until`: says what is due and asks both for their numbers once a second."""
    due, next_ask = sorted(due, key=lambda d: d[0]), 0
    while (now := time.time()) < until:
        while due and due[0][0] <= now:
            for friend, path in zip(friends, due.pop(0)[1]):
                media.speak(friend, path)
        if now >= next_ask:
            for friend in friends:
                stats.append({"t": round(time.time(), 2), "who": friend.name, "in": friend.ask("stats", quiet=True)})
            next_ask = now + 1
        time.sleep(0.05)


def case(recorder, friends, name, how, cut_s, out):
    a, b = friends
    for friend in friends:
        acts.join_call(friend)
    time.sleep(3)
    said = [[media.sentence(recorder, 100 * n + side, side) for side in (0, 1)] for n in range(2 + len(AFTER))]
    for friend in friends:
        friend.ask("record", folder=str(friend.files / "sound" / name))
    stats, begin = [], time.time()
    live(friends, begin + 2 + 2 * EVERY_S, stats, [(begin + 2 + EVERY_S * n, said[n]) for n in range(2)])
    gone = time.time()
    a.network("cut", how=how)
    live(friends, gone + cut_s, stats)
    a.network("back")
    back = time.time()
    live(friends, back + AFTER[-1] + 8, stats, [(back + at, said[2 + n]) for n, at in enumerate(AFTER)])
    for friend in friends:
        friend.ask("record_stop")
    folder = {f.name: f.files / "sound" / name for f in friends}
    heard = {}
    for speaker, listener in ((a, b), (b, a)):
        rows = voices.compare(voices.load(folder[speaker.name], "mouth"), voices.load(folder[listener.name], "ears"), latest=8.0)
        heard[f"{speaker.name}>{listener.name}"] = [{**row, "after_back_s": round(row["t"] - back, 1)} for row in rows]
    (out / f"{name}.json").write_text(json.dumps({"how": how, "cut_s": cut_s, "gone": gone, "back": back, "heard": heard, "stats": stats}))
    for pair, rows in heard.items():
        print(name, pair, " ".join(f"{r['after_back_s']:.0f}:{r.get('delay_ms') if r['heard'] else 'lost'}{'*' if 'faster_pct' in r else ''}" for r in rows), flush=True)
    for friend in friends:
        voices.pack(folder[friend.name])
        acts.leave_call(friend)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("built", type=Path)
    parser.add_argument("out", type=lambda p: Path(p).resolve())
    parser.add_argument("--cases", default="silent:20,link:20")
    given = parser.parse_args()
    recorder = Recorder(given.out / "run", given.out / "private")
    with Space(given.built, recorder.private / "space") as space:
        friends = [Friend(name, "web", recorder, space.way(), n) for name, n in (("ann", 1), ("ben", 2))]
        try:
            a, b = friends
            acts.found_space(b, "lab-pass-ben-1")
            acts.join(a, space.link(acts.invite(b), a.way), "lab-pass-ann-1")
            for n, text in enumerate(given.cases.split(",")):
                how, cut_s = text.split(":")
                case(recorder, friends, f"{how}-{cut_s}-{n}", how, float(cut_s), given.out)
        finally:
            for friend in friends:
                try:
                    friend.end()
                except FriendError as error:
                    print(error, file=sys.stderr)
    recorder.close()


if __name__ == "__main__":
    main()
