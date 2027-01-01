# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Rounds of named steps. A step that fails is kept with pictures and the screen reader tree, and the next one still gets its chance."""
import json
import os
import random
import time
import traceback
from pathlib import Path

from . import acts
from .friend import FriendError

# The table of progress: what the lab wants to have seen on every platform.
TABLE = {1: "set up a Space and make an invite", 2: "join with the invite link", 3: "messages both ways", 4: "a reaction", 5: "a picture sent and read back",
         6: "a call with sentences recognised both ways", 7: "camera", 8: "screen share", 9: "internet gone for 20 s and back", 10: "bad line",
         11: "app in the background while the call goes on", 12: "other window sizes, turning", 13: "what a screen reader is told", 14: "processor and memory",
         15: "notifications", 16: "update from the version before"}


class Story:
    """One round. `friends` are those whose pictures are taken after each step."""

    def __init__(self, recorder, seed):
        self.recorder, self.seed, self.pick = recorder, seed, random.Random(seed)
        self.friends, self.steps, self.ends = [], [], []

    def step(self, number, act, title=None):
        """Number 0 is for what stands in no row of the table. `act` gives back what was seen; a dict with `ok` False, or a FriendError, makes the step fail."""
        title = title or TABLE[number]
        # Each step draws from its own numbers, so that a slow step cannot change what the later ones do.
        self.pick.seed(f"{self.seed}/{number}/{title}")
        begin = time.time()
        self.recorder.write("story", title)
        try:
            told = act()
            ok = not isinstance(told, dict) or told.pop("ok", True)
        except FriendError as error:
            told, ok = str(error), False
        except Exception as error:  # A mistake of the lab must not take the later steps with it, and must not look like the app's.
            told, ok = f"LAB {type(error).__name__}: {error} {traceback.format_exc()[-400:]}", False
        self.steps.append({"number": number, "step": title, "ok": ok, "t": begin, "took": round(time.time() - begin, 1), "told": told})
        self.recorder.write("story", title, ok=ok, told=told)
        print("ok  " if ok else "FAIL", f"{number:2} {time.time() - begin:6.1f} s", title, "" if told is None else json.dumps(told, ensure_ascii=False), flush=True)
        for friend in self.friends:
            try:
                friend.look(f"{number:02d}-{title.replace(' ', '-').replace(',', '')[:40]}")
                if not ok:
                    friend.tree(f"{number:02d}-{len(self.steps)}")
                    acts.recover(friend)
            except FriendError as error:
                self.recorder.write(friend.name, "look", error=str(error))
        return ok

    def after(self, work):
        """Is done at the end of the round, whatever happened; the last one first."""
        self.ends.append(work)

    def close(self):
        for work in reversed(self.ends):
            try:
                work()
            except Exception as error:  # What cannot be tidied must not hide the result.
                print("tidying:", type(error).__name__, str(error)[:300], flush=True)
        self.ends = []


def untried_first(plan, earlier):
    """A round's (number, act) pairs, with what no earlier round had time for ahead of the rest, for the time may end again."""
    tried = {step["number"] for steps in earlier for step in steps}
    return sorted(plan, key=lambda entry: entry[0] in tried)


def summary(rounds, not_here, platform):
    """The table with one line for each step: in how many rounds it worked, or why it does not apply. Also for GitHub's own summary page."""
    lines = [f"| | step on {platform} | worked | what was told last |", "| --- | --- | --- | --- |"]
    for number, title in TABLE.items():
        tries = [step for steps in rounds for step in steps if step["number"] == number]
        good = [all(s["ok"] for s in steps if s["number"] == number) for steps in rounds if any(s["number"] == number for s in steps)]
        state = f"{sum(good)} of {len(good)} rounds" if good else "does not apply" if number in not_here else "not tried"
        last = next((s for s in reversed(tries) if not s["ok"]), tries[-1] if tries else None)
        told = not_here.get(number, "") if not last else json.dumps(last["told"], ensure_ascii=False)[:300]
        lines.append(f"| {number} | {title} | {state} | {told.replace('|', '/')} |")
    # What stands in no row of the table, such as whether the app starts at all.
    lines += [f"| + | {step['step']} | {'yes' if step['ok'] else 'no'} | {json.dumps(step['told'], ensure_ascii=False)[:300].replace('|', '/')} |" for steps in rounds for step in steps if step["number"] not in TABLE]
    text = "\n".join(lines)
    print(text, flush=True)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with Path(os.environ["GITHUB_STEP_SUMMARY"]).open("a") as page:
            page.write(text + "\n\n")
    return text
