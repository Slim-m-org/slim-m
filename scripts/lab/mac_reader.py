#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Does the app live while a screen reader reads it without a pause? The workflow plays it with `only=reader` and `only=reader-new`.

    mac_reader.py BUILT OUT [--minutes 8]
A program of its own reads the whole tree over and over. Meanwhile the two write and react, one answers with a picture as the other sends one,
and pictures, menus and the settings open and close. It counts crashes, refused updates of the tree, and what was on the screen but not in the tree.
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

from slimlab import acts
from slimlab.friend import HELPERS, Friend, FriendError
from slimlab.native import Space
from slimlab.recorder import Recorder

LEAST, MOST = 3, 10
PASSWORD = "lab-pass-dee-1"
FEW = 20  # Fewer readings than this a minute prove nothing.


class Reader:
    """The reading program of one life of the app."""

    def __init__(self, pid, folder, number):
        self.path = folder / f"reader-{number}.jsonl"
        self.out = self.path.open("w")
        self.program = subprocess.Popen([sys.executable, "-u", str(HELPERS / "mac_reader.py"), str(pid)], stdout=self.out, stderr=self.out)

    def end(self):
        self.program.terminate()
        self.program.wait(10)
        self.out.close()
        lines = [json.loads(line) for line in self.path.read_text().splitlines() if line.startswith("{")]
        return lines[-1]["reads"] if lines else 0


class Messages:
    """What the friend's account does without a screen: taking pictures away again."""

    def __init__(self, url):
        self.url, self.token = url, None
        self.token = self._ask("POST", "/auth/login", {"username": "dee", "password": PASSWORD, "device_name": "lab"})["access_token"]
        self.channel = next(c["id"] for c in self._ask("GET", "/channels") if c["name"] == "general")

    def _ask(self, method, path, body=None):
        head = {"Content-Type": "application/json", **({"Authorization": f"Bearer {self.token}"} if self.token else {})}
        request = urllib.request.Request(self.url + path, json.dumps(body).encode() if body else None, head, method=method)
        try:
            with urllib.request.urlopen(request, timeout=20) as answer:
                text = answer.read()
        except OSError as error:
            raise FriendError(f"{method} {path}: {error}") from error
        return json.loads(text) if text else None

    def delete(self, text):
        for message in self._ask("GET", f"/channels/{self.channel}/messages"):
            if message.get("content") == text:
                self._ask("DELETE", f"/channels/{self.channel}/messages/{message['id']}")


def settle(friend, tries=3):
    """Into the channel. The tree can already be broken here, so a try that fails tells what was in it and what the engine refused."""
    for left in reversed(range(tries)):
        try:
            return acts.open_channel(friend)
        except FriendError as error:
            print(json.dumps({"no channel yet": str(error)[:200], "refused": friend.ask("refused", quiet=True), "in the tree": acts.names(friend)[:60]}), flush=True)
            if not left:
                raise
            friend.key(key="Escape")


def in_tree(friend, name, role=None):
    friend.find(name=name, role=role, by="tree", timeout=8)


def message_menu(cas, text, seen):
    """Right-click on words, not on a picture, which has a menu of its own. Replies by the picture when the tree lacks the menu."""
    cas.tap(name=text, button=3)
    try:
        item = cas.find(name="Thumbs up", role="button", by="tree", timeout=8)
        seen["in the tree"] += 1
        seen["of those squashed"] += item["h"] < 20  # Its buttons are 30 high.
    except FriendError:
        seen["not in the tree"] += 1
    cas.tap(name="Reply", exact=True, by="picture")


def rounds(cas, dee, messages, seen):
    """Endless: (what, act). In the order in which the app broke before: words, a reaction, a reply, then one picture each way."""
    number = 0
    while True:
        number += 1
        theirs, own, words, answer = (f"{kind} {number}" for kind in ("lemon picture", "maple picture", "cedar words", "birch words"))

        def talk(words=words, answer=answer):
            acts.write(cas, "general", words)
            in_tree(dee, words)
            acts.write(dee, "general", answer)
            in_tree(cas, answer)

        def settings():
            cas.tap(name="Personal settings", role="button")
            in_tree(cas, "Close settings", "button")
            cas.key(key="Escape")
            in_tree(cas, "general", "button")

        def viewer():
            cas.tap(name="fullscreen", role="button", by="tree")
            in_tree(cas, "Close image")
            cas.key(key="Escape")
            in_tree(cas, "general", "button")

        def hints():
            for name in ("Pinned messages", "Threads", "Toggle member list"):
                cas.hover(name=name)
                time.sleep(0.9)

        def goes(text=theirs):
            messages.delete(text)
            cas.gone(name=text, timeout=10)

        yield "words go both ways", talk
        yield "the other one reacts", lambda words=words: acts.react(dee, words, "Celebrate")
        yield "a reply is begun from the menu", lambda text=answer: message_menu(cas, text, seen)
        yield "a picture is sent", lambda text=own, code=500 + number: (acts.send_picture(cas, "general", code, text), in_tree(dee, text))
        yield "a picture comes", lambda text=theirs, code=number: (acts.send_picture(dee, "general", code, text), in_tree(cas, text))
        yield "the picture is opened", viewer
        yield "hints show", hints
        yield "the settings open", settings
        yield "a picture goes", goes


def watch(cas, dee, messages, folder, minutes, clock=time.monotonic, reader=Reader):
    told = {"crashes": [], "refused": {}, "acts": {}, "reads": 0, "menu": {"in the tree": 0, "not in the tree": 0, "of those squashed": 0}}

    def heard():
        for words, count in cas.ask("refused", quiet=True).items():
            told["refused"][words] = told["refused"].get(words, 0) + count

    begin, life = clock(), 1
    reading = reader(cas.ask("pid"), folder, life)
    try:
        for what, act in rounds(cas, dee, messages, told["menu"]):
            if clock() > begin + minutes * 60:
                break
            tries = told["acts"].setdefault(what, {"went well": 0, "not": 0, "last": ""})
            failed = False
            try:
                act()
                tries["went well"] += 1
            except FriendError as error:
                failed = True
                tries["not"] += 1
                tries["last"] = str(error)[:300]
            heard()
            if cas.ask("alive", quiet=True):
                if failed:  # Only then: an Escape after a good reply would end it.
                    cas.key(key="Escape")
                continue
            told["crashes"].append({"minute": round((clock() - begin) / 60, 2), "while": what})
            print(f"the app ended while {what}", flush=True)
            told["reads"] += reading.end()
            life += 1
            try:
                cas.start(fresh=False)
                settle(cas)
            except FriendError as error:
                told["not started again"] = str(error)[:300]
                reading = None
                break
            reading = reader(cas.ask("pid"), folder, life)
    finally:
        told["minutes"] = round((clock() - begin) / 60, 2)
        told["reads"] += reading.end() if reading else 0
        heard()
    return told


def verdict(told):
    """(words for the run's page, whether the tree held)."""
    minutes, refused = told.get("minutes", 0), sum(told["refused"].values())
    enough = minutes >= LEAST and told["reads"] >= FEW * minutes and all(a["went well"] for a in told["acts"].values())
    held = not told["crashes"] and not refused
    lines = ["| minutes | whole readings | crashes | refused updates | |", "| --- | --- | --- | --- | --- |",
             f"| {minutes} | {told['reads']} | {len(told['crashes'])} | {refused} | {'held' if held and enough else 'BROKE' if not held else 'too little was tried'} |", "",
             "| act | went well | not | the last time it did not |", "| --- | --- | --- | --- |",
             *(f"| {what} | {a['went well']} | {a['not']} | {a['last'].replace('|', '/')[:160]} |" for what, a in told["acts"].items()), "",
             "The message menu: " + ", ".join(f"{count} {what}" for what, count in told["menu"].items()) + ".", "",
             *(f"- {count} x {words}" for words, count in sorted(told["refused"].items(), key=lambda pair: -pair[1])[:10])]
    return "\n".join(lines), held and enough


def play(given, recorder):
    with Space(given.built, recorder.private / "space") as space:
        cas = Friend("cas", "macos", recorder, space.way(), 1, {"LAB_APP": str(given.built / "slimm_app.app")})
        dee = Friend("dee", "web", recorder, space.way(), 2)
        try:
            acts.found_space(dee, PASSWORD)
            acts.join(cas, space.link(acts.invite(dee), cas.way), "lab-pass-cas-1")
            settle(cas)
            acts.open_channel(dee)
            return watch(cas, dee, Messages(dee.way.url), recorder.folder, given.minutes)
        finally:
            for friend in (cas, dee):
                friend.end()
            for log in (recorder.private / "space/servers").glob("*.log"):
                shutil.copy(log, recorder.folder)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("built", type=lambda p: Path(p).resolve())
    parser.add_argument("out", type=lambda p: Path(p).resolve())
    parser.add_argument("--minutes", type=lambda m: min(max(int(m), LEAST), MOST), default=8, help=f"{LEAST} to {MOST}")
    given = parser.parse_args()
    recorder = Recorder(given.out / "watch", given.out / "private")
    try:
        told = play(given, recorder)
    finally:
        recorder.close()
    text, held = verdict(told)
    print(text, flush=True)
    (given.out / "results.json").write_text(json.dumps(told, indent=1))
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with Path(os.environ["GITHUB_STEP_SUMMARY"]).open("a") as page:
            page.write(text + "\n\n")
    return int(not held)


if __name__ == "__main__":
    sys.exit(main())
