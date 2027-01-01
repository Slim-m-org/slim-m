#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A made-up person uses the real slim-m Mac app through its screen, together with a friend in a browser, on a throwaway Space. See README.md.

    mac_story.py BUILT OUT [--rounds 3] [--steps 1-6,9] [--platform macos] [--seed 1]
BUILT holds slimm-server, livekit, web/, slimm_app.app and, for step 16, before/slim-m.app. `--platform web` plays the same story with two browsers, to try the lab itself.
"""
import argparse
import contextlib
import json
import os
import random
import shutil
import socket
import subprocess
import sys
import time
import traceback
import types
from pathlib import Path

from slimlab import acts, window_checks
from slimlab.friend import HELPERS, Friend, FriendError
from slimlab.native import Space
from slimlab.recorder import Recorder
from slimlab.steps import Steps

from slimlab.story import TABLE, Story, summary

NOT_HERE = {15: "the Mac app does not post notifications of its own yet, so there is nothing to see"}
SIZES = ((800, 600), (1000, 640), (640, 560))


def numbers(text):
    """1-6,9 as numbers."""
    parts = [part.split("-") for part in text.split(",")]
    return {n for part in parts for n in range(int(part[0]), int(part[-1]) + 1)}


def first_space(story, recorder, built, env, platform):
    """Step 1: the app founds a Space of its own and makes an invite, and the invite lets the browser in."""
    with Space(built, recorder.private / "first", "First") as space:
        app, web = (Friend(name, kind, recorder, space.way(), number, env) for name, kind, number in (("ann", platform, 1), ("ben", "web", 2)))
        try:
            acts.found_space(app, "lab-pass-ann-1")
            link = acts.invite(app)
            acts.join(web, space.link(link, web.way), "lab-pass-ben-1")
            text = f"hello {random.Random(story.seed).randrange(10**6)}"
            acts.open_channel(app, "general")
            acts.open_channel(web, "general")
            acts.write(web, "general", text)
            app.find(name=text, timeout=15)
            return {"invite": "/invite/" in link, "the invited friend's words arrive": True}
        finally:
            for friend in (app, web):
                with_care(friend.look, "first-space")
                with_care(friend.end)
            for log in (recorder.private / "first/servers").glob("*.log"):
                shutil.copy(log, recorder.folder / f"first-{log.name}")


@contextlib.contextmanager
def short_computer_name(host=None, run=subprocess.run):
    """The version before sends the computer's whole name at sign-up, and the server takes 64 characters; GitHub's Macs have longer ones."""
    host = host or socket.gethostname()
    if len(f"Mac - {host}") <= 64 or not os.environ.get("GITHUB_ACTIONS"):
        yield False
        return
    rename = lambda name: run(["sudo", "-n", "scutil", "--set", "HostName", name], check=True, timeout=30)
    rename("lab-mac")
    try:
        yield True
    finally:
        rename(host)


def signer(app, run=subprocess.run):
    """Who signed an app. The login keychain lets another signer at a secret only after asking, with a password."""
    told = run(["codesign", "-dv", "--verbose=2", str(app)], capture_output=True, text=True, timeout=30).stderr
    return next((line.split("=", 1)[1] for line in told.splitlines() if line.startswith("TeamIdentifier=")), "unknown")


def stuck(friend, error, old_app, new_app):
    """What tells a question of the system, asked because the lab's build is signed unlike a release, from a fault of the app."""
    with_care(friend.look, "update-stuck")
    try:
        around = friend.ask("around")
    except FriendError as unseen:
        around = {"asked": str(unseen)[:100], "windows": []}
    others = sorted({w["owner"] for w in around["windows"] if w["layer"] < 1000 and w["w"] > 100 and w["h"] > 50} - {"slim-m", "Window Server", "Dock", "Finder"})
    return f"{error}; signed by: before {signer(old_app)}, after {signer(new_app)}; other windows: {others}; macOS asked: {around['asked']}"


def update(story, recorder, space, built, env):
    """Step 16: the version before is in use, the new one is put in its place, and the person goes on where they were."""
    place = recorder.private / "Applications/slim-m.app"
    put = lambda app: (shutil.rmtree(place, ignore_errors=True), shutil.copytree(app, place, symlinks=True))
    put(built / "before/slim-m.app")
    host, old = story.friends[-1], Friend("eve", "macos", recorder, space.way(), 3, {**env, "LAB_APP": str(place)})
    try:
        acts.open_channel(host)  # Step 8 leaves the friend on the call's screen, where no message shows.
        with short_computer_name() as renamed:
            try:
                acts.join(old, space.link(acts.invite(host), old.way), "lab-pass-eve-1")
            except FriendError as error:
                if "ended by itself" not in str(error):
                    raise
                # Once or every time, and whether a window of the system was answered just before: the log alone told neither.
                try:
                    old.start(fresh=False)
                    second = "a second start stays"
                except FriendError:
                    second = "a second start ends too"
                raise FriendError(f"{error}; {second}; answered: {old.ask('around')['asked']}") from error
        had = old.ask("version")
        acts.open_channel(old)
        words = [f"{when} {random.Random(story.seed).randrange(10**6)}" for when in ("before", "after")]
        acts.write(old, "general", words[0])
        host.find(name=words[0], timeout=15)
        old.look("before-the-update")
        old.stop()
        put(built / "slimm_app.app")
        try:
            new = old.start(fresh=False)["version"]
        except FriendError as error:
            raise FriendError(stuck(old, error, built / "before/slim-m.app", place)) from error
        found = old.find_any(names=["Message #general", "general", "Username", "Connect to a Space"], timeout=60)
        old.look("after-the-update")
        if found in ("Username", "Connect to a Space"):
            raise FriendError("after the update the app asks to sign in again")
        acts.open_channel(old)
        old.find(name=words[0], timeout=15)
        acts.write(old, "general", words[1])
        host.find(name=words[1], timeout=15)
        return {"from": had, "to": new, "still signed in": True, "messages before and after": True, "signed up under a shortened computer name": renamed, "asked by macOS": old.ask("around")["asked"]}
    finally:
        with_care(old.tree, "update")
        with_care(old.end)


def the_window(story, recorder, app):
    """The window of the untouched app: it stays, grows, hides and quits as it should."""
    friend = Friend("una", "macos", recorder, types.SimpleNamespace(url=""), 1, {"LAB_APP": str(app)})

    def told(check):
        try:
            return check(friend.ask)
        except FriendError:
            with_care(friend.look, "window")
            with_care(friend.tree, "window")
            raise

    try:
        for title, check in window_checks.CHECKS:
            story.step(0, lambda: told(check), title)
    finally:
        with_care(friend.end)


def with_care(act, *given):
    try:
        act(*given)
    except FriendError as error:
        print("    ", str(error)[:200], flush=True)


def missing(built, platform):
    """The parts without which no story can be told."""
    parts = ["slimm-server", "livekit", "web/index.html"] + (["slimm_app.app/Contents/MacOS/slimm_app"] if platform == "macos" else [])
    return [part for part in parts if not (built / part).is_file()]


def play(number, given, wanted, steps_done):
    seed = given.seed + number - 1
    recorder = Recorder(given.out / f"round-{number}", given.out / "private" / f"round-{number}", seed=seed, platform=given.platform)
    story = Story(recorder, seed)
    story.steps = steps_done
    print(f"== round {number}, seed {seed}", flush=True)
    try:
        if given.platform == "macos" and not given.app:
            given.app = given.built / "slimm_app.app"
            the_window(story, recorder, given.app)
        env = {"LAB_APP": str(given.app), "LAB_SIZE": given.size}
        if 1 in wanted:
            story.step(1, lambda: first_space(story, recorder, given.built, env, given.platform))
        space = Space(given.built, recorder.private / "second").up()
        story.after(space.down)
        story.after(lambda: [shutil.copy(log, recorder.folder) for log in (recorder.private / "second/servers").glob("*.log")])
        app, web = (Friend(name, kind, recorder, space.way(), n, env) for name, kind, n in (("cas", given.platform, 1), ("dee", "web", 2)))
        story.friends += [app, web]
        for friend in story.friends:
            story.after(friend.end)
        steps = Steps(story, app, web)

        def join():
            acts.join(app, space.link(acts.invite(web), app.way), f"lab-pass-{app.name}-1")
            for friend in (web, app):
                acts.open_channel(friend, "general")
            return web.ask("browser")

        if not story.step(0, lambda: acts.found_space(web, "lab-pass-dee-1"), "the friend in the browser sets up a Space"):
            return
        if not story.step(2, join):
            # One more person tries, so that a single slip does not cost all the later steps; the first try still counts as failed.
            story.friends.remove(app)
            with_care(app.end)
            app = Friend("gil", given.platform, recorder, space.way(), 1, env)
            story.friends.insert(0, app)
            story.after(app.end)
            steps = Steps(story, app, web)
            if not story.step(2, join, "join with the invite link, second try"):
                if 12 in wanted and given.platform != "web":
                    story.step(12, lambda: steps.sizes(SIZES), "window sizes, before joining")
                return
        plan = [(3, steps.messages), (4, steps.reaction), (5, steps.picture), (6, steps.call), (13, steps.reader), (14, steps.cost), (7, steps.camera), (8, steps.screen),
                (9, lambda: steps.cut(("link", "silent")[number % 2])), (10, steps.bad_line), (11, steps.away), (12, lambda: steps.sizes(SIZES))]
        for step, act in plan:
            if step in wanted:
                story.step(step, act)
        if 6 in wanted:
            story.step(0, lambda: steps.clips("lab-pass-dee-1"), "soundboard clips, also in the Ogg form that copied Discord sounds have")
        if given.platform != "web":
            recorder.write(app.name, "around", told=app.ask("around"))
            if 8 in wanted:
                story.step(8, steps.one_window, "screen share of one window")
            if 16 in wanted and (given.built / "before/slim-m.app").exists():
                with_care(app.stop)  # Two copies of the app would share what they keep.
                story.friends.remove(app)
                story.step(16, lambda: update(story, recorder, space, given.built, env))
    finally:
        recorder.close(steps=story.steps)
        story.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("built", type=lambda p: Path(p).resolve())
    parser.add_argument("out", type=lambda p: Path(p).resolve())
    parser.add_argument("--rounds", type=int, default=1)
    parser.add_argument("--steps", type=numbers, default=set(TABLE))
    parser.add_argument("--platform", default="macos")
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--size", default="1280x800", help="window of the browser that plays the app with --platform web")
    parser.add_argument("--only-check", action="store_true", help="only tell whether BUILT has every part")
    given = parser.parse_args()
    given.app = None
    if gone := missing(given.built, given.platform):
        print(f"::error::the story cannot begin without {', '.join(gone)} in {given.built.name}/")
        return 2
    if given.only_check:
        return 0
    begin, rounds = time.time(), []
    for number in range(1, given.rounds + 1):
        rounds.append([])
        try:
            play(number, given, given.steps, rounds[-1])
        except Exception:  # A round that breaks off must not take the others and the table with it.
            traceback.print_exc()
            rounds[-1].append({"number": 2, "step": "the round broke off", "ok": False, "told": "LAB " + traceback.format_exc()[-300:]})
    summary(rounds, NOT_HERE if given.platform == "macos" else {}, given.platform)
    (given.out / "rounds.json").write_text(json.dumps(rounds, indent=1, ensure_ascii=False))
    print(f"{time.time() - begin:.0f} s")
    return int(any(not s["ok"] for steps in rounds for s in steps))


if __name__ == "__main__":
    sys.exit(main())
