#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Only the message box after a picture, many times over: two browsers, no Mac app. The workflow plays it with `only=paste`.

    mac_paste.py BUILT OUT [--tries 20] [--seed 1]
The typing one starts each try on a freshly loaded page: the other one sends a picture, then this one pastes a picture, picks one from a file or adds none, and types.
A "menu" kind first does on that page what the story's person did before the box went dead: reacts to a message from its menu, then writes a line.
"""
import argparse
import json
import os
import random
import shutil
import sys
import time
from pathlib import Path

from slimlab import acts
from slimlab.friend import Friend, FriendError
from slimlab.native import Space
from slimlab.recorder import Recorder

KINDS = ("paste", "file", "none", "menu-paste", "menu-file", "menu-none")
EVERY = 20  # The server lets one account upload ten files at once and then one in 20 s.


def outcome(error):
    """The sender always pastes, so its own missing cursor says nothing about the kind of the try."""
    if "'Remove attachment' not seen" in error and error.startswith("dee:"):
        return "no picture"  # The paste went nowhere, which is how a box without the focus shows before anything is typed.
    if "no cursor in" not in error:
        return "other"
    return "sender: no cursor" if error.startswith("cas:") else "no cursor"


def fresh_page(friend):
    """Over plain http a reload signs out, so a fresh page starts with signing in."""
    friend.ask("reload")
    friend.fill(name="Username", role="field", text=friend.name, timeout=30)
    friend.fill(name="Password", role="field", text=f"lab-pass-{friend.name}-1", secret=True)
    friend.tap(name="Sign in", role="button", exact=True)
    friend.find(name="Text", role="button", timeout=30)
    time.sleep(2)  # The rows still move as the list fills, and a tap on a moving row folds the group instead.
    if "general" not in acts.names(friend):
        friend.tap(name="Text", role="button", exact=True)  # A group folded on an earlier page stays folded.
    if not any(n.startswith("Message #general") for n in acts.names(friend)):
        friend.tap(name="general", role="button", exact=True, still=1.5)
    friend.find(name="Message #general", role="field", timeout=30)


def use_menu(cas, dee, pick):
    text = f"react {pick.randrange(10**6)}"
    acts.write(cas, "general", text)
    dee.find(name=text, timeout=30)
    acts.react(dee, text, pick.choice(acts.REACTIONS))
    after = f"after {pick.randrange(10**6)}"
    acts.write(dee, "general", after)
    cas.find(name=after, timeout=30)


def attempt(kind, cas, dee, pick, seen):
    """`seen` gets what lay over the box just before it was tapped."""
    """The part of step 5 in which the failing person is: a picture arrives, then the message box is used."""
    fresh_page(dee)
    menu, _, added = kind.rpartition("-")
    if menu:
        use_menu(cas, dee, pick)
    code, caption = pick.randrange(1, 16384), f"seen {pick.randrange(10**6)}"
    acts.send_picture(cas, "general", code, caption)
    dee.find(name=caption, timeout=30)
    path = str(dee.recorder.private / f"picture-{code + 1}.png")
    dee.ask("draw", path=path, code=code + 1)
    seen["covered"] = dee.ask("over", name="Message #general", role="field")
    dee.tap(name="Message #general", role="field")
    time.sleep(0.4)
    if added == "paste":
        dee.paste_file(path=path)
    elif added == "file":
        dee.attach_file(path=path, name="Attach a file", role="button")
    if added != "none":
        dee.find(name="Remove attachment", timeout=15)
    reply = f"back {pick.randrange(10**6)}"
    spot = dee.fill(name="Message #general", role="field", text=reply)
    acts.send(dee)
    cas.find(name=reply, timeout=30)
    return spot.get("taps", 1)


def table(results):
    lines = ["| before typing | tries | box covered | worked | needed a second tap | no cursor | no picture | failed otherwise |", "| --- | --- | --- | --- | --- | --- | --- | --- |"]
    for kind in KINDS:
        of = [r for r in results if r["kind"] == kind]
        counts = [sum(r["outcome"] == o for r in of) for o in ("worked", "no cursor", "no picture", "other")]
        covered, again = sum(bool(r.get("covered")) for r in of), sum(r.get("taps") == 2 for r in of)
        lines.append(f"| {kind} | {len(of)} | {covered} | {counts[0]} | {again} | {counts[1]} | {counts[2]} | {counts[3]} |")
    senders = sum(r["outcome"] == "sender: no cursor" for r in results)
    return "\n".join([*lines, "", f"The sender, which always pastes, got no cursor {senders} times."])


def play(given, recorder, results):
    pick = random.Random(given.seed)
    with Space(given.built, recorder.private / "space") as space:
        cas, dee = (Friend(name, "web", recorder, space.way(), number) for number, name in enumerate(("cas", "dee"), 1))
        kept = set()
        try:
            acts.found_space(dee, "lab-pass-dee-1")
            acts.join(cas, space.link(acts.invite(dee), cas.way), "lab-pass-cas-1")
            for number in range(1, given.tries + 1):
                kind = KINDS[(number - 1) % len(KINDS)]
                result, begun = {"try": number, "kind": kind}, time.monotonic()
                try:
                    result.update(taps=attempt(kind, cas, dee, pick, result), outcome="worked")
                    if kind not in kept:
                        kept.add(kind)
                        dee.ask("focus_log", why=f"worked-{kind}")
                except FriendError as error:
                    result.update(outcome=outcome(str(error)), told=str(error)[:400])
                    if result["outcome"] == "no picture":
                        dee.ask("focus_log", why="no-picture")
                    for friend in (cas, dee):
                        try:
                            friend.look(f"{number:02d}-{kind}")
                            friend.tree(f"{number:02d}-{kind}")
                        except FriendError as unseen:
                            print("    ", str(unseen)[:200], flush=True)
                if result["outcome"] != "worked":
                    try:
                        fresh_page(cas)  # The sender may be left with a picture in its box.
                    except FriendError as error:
                        print("    ", str(error)[:200], flush=True)
                results.append(result)
                recorder.write("story", f"try {number}", **result)
                print(json.dumps(result), flush=True)
                if number < given.tries:
                    time.sleep(max(0, begun + EVERY - time.monotonic()))
        finally:
            for friend in (cas, dee):
                friend.end()
            for log in (recorder.private / "space/servers").glob("*.log"):
                shutil.copy(log, recorder.folder)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("built", type=lambda p: Path(p).resolve())
    parser.add_argument("out", type=lambda p: Path(p).resolve())
    parser.add_argument("--tries", type=int, default=20)
    parser.add_argument("--seed", type=int, default=1)
    given = parser.parse_args()
    recorder, results = Recorder(given.out / "tries", given.out / "private", seed=given.seed), []
    try:
        play(given, recorder, results)
    finally:
        text = table(results)
        print(text, flush=True)
        (given.out / "results.json").write_text(json.dumps(results, indent=1))
        if os.environ.get("GITHUB_STEP_SUMMARY"):
            with Path(os.environ["GITHUB_STEP_SUMMARY"]).open("a") as page:
                page.write(text + "\n\n")
        recorder.close()
    return int(len(results) < given.tries or any(r["outcome"] != "worked" for r in results))


if __name__ == "__main__":
    sys.exit(main())
