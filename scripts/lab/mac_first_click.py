#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""One click into a window that is not the active one: does it act? The workflow plays it with `only=first-click`.

    mac_first_click.py BUILT OUT [--tries 5]
First small native windows, to see what macOS itself does, then ordinary buttons of the app, then "Stop sharing" with the shared window in front.
"""
import argparse
import json
import os
import shutil
import sys
import time
import urllib.request
from pathlib import Path

from slimlab import acts
from slimlab.friend import Friend, FriendError
from slimlab.native import Space
from slimlab.recorder import Recorder

NATIVE = ("accepts", "refuses", "covered")
TARGETS = ("member list button", "channel row", "search field")
HOLDS = (0, 50, 150)
LEAST = 5
PASSWORD = "lab-pass-dee-1"


def combos(tries):
    for active in (False, True):
        for move in (True, False):
            for hold in HOLDS:
                for number in range(1, tries + 1):
                    yield {"state": "active" if active else "inactive", "move": move, "hold": hold, "try": number}


def within(acted, seconds=3):
    end = time.monotonic() + seconds
    while True:
        if acted():
            return True
        if time.monotonic() > end:
            return False
        time.sleep(0.1)


def judge(friend, given, spot, acted, native=False, seconds=3):
    """One try. `second` tells a click that was swallowed from a button that does nothing."""
    active = given["state"] == "active"
    if friend.ask("stage", active=active, native=native, quiet=True) != active:
        return {**given, "outcome": "not set up"}
    click = lambda: friend.ask("once", x=spot["x"], y=spot["y"], move=given["move"], hold=given["hold"] / 1000)
    click()
    if within(acted, seconds):
        return {**given, "outcome": "first"}
    time.sleep(0.6)  # Else the next click counts as the second half of a double click.
    click()
    return {**given, "outcome": "second" if within(acted, seconds) else "never"}


def centre(item):
    return {"x": item["x"] + item["w"] / 2, "y": item["y"] + item["h"] / 2}


def native_try(friend, given, spot):
    before = []

    def acted():
        return friend.ask("native_heard", quiet=True)[len(before):].count("up") > 0

    before.extend(friend.ask("native_heard", quiet=True))
    return judge(friend, given, spot, acted, native=True)


def has_name(friend, wanted):
    return any(wanted(item) for item in friend.visible())


def app_try(friend, given, target, spots):
    if target == "search field":
        # An open palette hides the rail from the tree.
        closed = lambda: has_name(friend, lambda i: i["name"] == "Personal settings")
        if not closed():
            friend.key(key="Escape")
        result = judge(friend, given, spots["search"], lambda: not closed())
        if result["outcome"] in ("first", "second"):
            friend.key(key="Escape")
            within(closed)
        return result
    if target == "channel row":
        header = lambda name: has_name(friend, lambda i: i["role"] in ("text", "heading") and i["name"] == name)
        name = "quiet" if header("general") else "general"
        return judge(friend, given, centre(friend.ask("find", name=name, role="button", quiet=True)), lambda: header(name))
    shown = lambda: has_name(friend, lambda i: i["name"].startswith("MEMBERS"))
    was = shown()
    return judge(friend, given, centre(friend.ask("find", name="Toggle member list", quiet=True)), lambda: shown() != was)


def share_try(friend, given):
    acts.share_screen(friend, ("Lab pattern",))
    friend.find(name="Stop sharing", role="button", timeout=20)
    time.sleep(3)  # The stage changes height as the picture gets its shape.
    spot = centre(friend.find(name="Stop sharing", role="button"))
    result = judge(friend, given, spot, lambda: not has_name(friend, lambda i: i["name"] == "Stop sharing"), seconds=8)  # Stopping takes longer than a button.
    if result["outcome"] != "first":
        try:
            acts.stop_sharing(friend)
        except FriendError as error:
            print("    ", str(error)[:200], flush=True)
    return result


def tried(results, part, what, given, one):
    try:
        result = one(given)
    except FriendError as error:
        result = {**given, "outcome": "error", "told": str(error)[:300]}
    results.append({"part": part, "what": what, **result})
    print(json.dumps(results[-1]), flush=True)


def table(results):
    kinds = ("first", "second", "never", "not set up", "error")
    head = "| tries | acted on the first click | only on a second | never | not set up | error |"

    def rows(keys):
        groups = {}
        for result in results:
            groups.setdefault(tuple(str(result[k]) for k in keys), []).append(result["outcome"])
        return ["| " + " | ".join([*group, str(len(of)), *(str(of.count(k)) for k in kinds)]) + " |" for group, of in groups.items()]

    lines = []
    for keys in (("part", "what", "state"), ("part", "what", "state", "move", "hold")):
        columns = [*keys, *head.strip("| ").split(" | ")]
        lines += ["| " + " | ".join(columns) + " |", "|" + " --- |" * len(columns), *rows(keys), ""]
    return "\n".join(lines)


def second_channel(url):
    def ask(path, body, token=None):
        head = {"Content-Type": "application/json", **({"Authorization": f"Bearer {token}"} if token else {})}
        with urllib.request.urlopen(urllib.request.Request(url + path, json.dumps(body).encode(), head), timeout=20) as answer:
            return json.loads(answer.read())

    token = ask("/auth/login", {"username": "dee", "password": PASSWORD, "device_name": "lab"})["access_token"]
    ask("/channels", {"name": "quiet", "kind": "text"}, token)


def play(given, recorder, results):
    tries = max(given.tries, LEAST)
    with Space(given.built, recorder.private / "space") as space:
        env = {"LAB_APP": str(given.built / "slimm_app.app")}
        cas, dee = Friend("cas", "macos", recorder, space.way(), 1, env), Friend("dee", "web", recorder, space.way(), 2)
        try:
            acts.found_space(dee, PASSWORD)
            second_channel(dee.way.url)
            acts.join(cas, space.link(acts.invite(dee), cas.way), "lab-pass-cas-1")
            acts.open_channel(cas)
            cas.find(name="quiet", role="button", timeout=20)
            cas.other_window()
            cas.background()
            for kind in NATIVE:
                spot = cas.native(kind=kind)
                for one in combos(tries):
                    tried(results, "native", kind, one, lambda g: native_try(cas, g, spot))
                cas.native_end()
            cas.foreground()
            spots = {"search": centre(cas.find(name="Search", role="field", timeout=60))}
            cas.look("before-the-clicks")
            for target in TARGETS:
                for one in combos(tries):
                    tried(results, "app", target, one, lambda g: app_try(cas, g, target, spots))
                cas.look(f"after-{target.replace(' ', '-')}")
            for state in ("inactive", "active"):
                for number in range(1, tries + 1):
                    one = {"state": state, "move": True, "hold": 50, "try": number}
                    tried(results, "app, shared window", "stop sharing", one, lambda g: share_try(cas, g))
        finally:
            for friend in (cas, dee):
                friend.end()
            for log in (recorder.private / "space/servers").glob("*.log"):
                shutil.copy(log, recorder.folder)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("built", type=lambda p: Path(p).resolve())
    parser.add_argument("out", type=lambda p: Path(p).resolve())
    parser.add_argument("--tries", type=int, default=LEAST, help=f"of each kind, never fewer than {LEAST}")
    given = parser.parse_args()
    recorder, results = Recorder(given.out / "tries", given.out / "private"), []
    whole = False
    try:
        play(given, recorder, results)
        whole = True
    finally:
        text = table(results)
        print(text, flush=True)
        (given.out / "results.json").write_text(json.dumps(results, indent=1))
        if os.environ.get("GITHUB_STEP_SUMMARY"):
            with Path(os.environ["GITHUB_STEP_SUMMARY"]).open("a") as page:
                page.write(text + "\n\n")
        recorder.close()
    # Swallowed clicks are the finding, so only tries that could not be made turn the run red.
    return int(not whole or any(r["outcome"] in ("error", "not set up") for r in results))


if __name__ == "__main__":
    sys.exit(main())
