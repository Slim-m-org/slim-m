# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A friend as the scripts see one: the same calls on every platform, each written down with its time."""
import json
import os
import queue
import subprocess
import sys
import threading
import time
from pathlib import Path

from .recorder import pick

HELPERS = Path(__file__).resolve().parent.parent / "friend"
PHONES = ("iphone", "android")


class FriendError(Exception):
    pass


class Friend:
    """`way` is the friend's own way to the Space (native.Space.way). What a platform needs beside it goes into `env`."""

    starts = {}  # What the app's own start needs to be told on this machine.

    def __init__(self, name, platform, recorder, way, number=0, env=None):
        self.name, self.platform, self.recorder, self.way, self.number = name, platform, recorder, way, number
        self.files = recorder.folder / name
        self.files.mkdir()
        self.said = (self.files / "agent.log").open("ab")
        self.pipe = subprocess.Popen([sys.executable, "-u", str(HELPERS / "agent.py")], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.said, text=True, bufsize=1,
                                     env={**os.environ, "PLATFORM": platform, "NUMBER": str(number), **(env or {})})
        self.answers, self.count, self.lock = queue.Queue(), 0, threading.Lock()
        threading.Thread(target=self._read, daemon=True).start()
        try:
            ready = self.answers.get(timeout=180)
        except queue.Empty:
            ready = None
        if not ready:
            raise FriendError(f"{name}: the helper did not start: " + (self.files / "agent.log").read_text()[-800:])

    @property
    def phone(self):
        return self.platform in PHONES

    def _read(self):
        for line in self.pipe.stdout:
            self.answers.put(json.loads(line))
        self.answers.put(None)

    def ask(self, what, within=90, quiet=False, **args):
        begin = time.time()
        with self.lock:
            self.count += 1
            try:
                self.pipe.stdin.write(json.dumps({"id": self.count, "do": what, "args": args}) + "\n")
                answer = self.answers.get(timeout=within)
                while answer and answer.get("id") != self.count:
                    answer = self.answers.get(timeout=within)
            except queue.Empty:
                answer = {"error": f"no answer in {within} s"}
            except OSError:
                answer = None
        answer = answer or {"error": "the helper ended: " + (self.files / "agent.log").read_text()[-300:]}
        if not quiet:
            told = {"error": answer["error"]} if "error" in answer else {"saw": pick(answer.get("value"))}
            self.recorder.write(self.name, what, args=args, took=round(time.time() - begin, 3), **told)
        if "error" in answer:
            raise FriendError(f"{self.name}: {what} {args}: {answer['error']}")
        return answer.get("value")

    def __getattr__(self, what):
        if what.startswith("_"):
            raise AttributeError(what)
        return lambda **args: self.ask(what, **args)

    def network(self, what, **args):
        """cut, back, slow or change: see relay.Way. Only this friend's way to the Space is touched."""
        self.recorder.write(self.name, "network_" + what, args=args)
        return getattr(self.way, what)(**args)

    def look(self, why, width=1280):
        """A small picture into the run's folder, with the visible things beside it as text."""
        self.recorder.shots += 1
        name = f"{self.recorder.shots:04d}-{why}.webp"
        self.ask("shot", path=str(self.files / name), width=width, quality=50, quiet=True)
        lines = [f"{i['role']:9} {int(i['x']):5} {int(i['y']):5} {int(i['w']):5} {int(i['h']):5}  {i['name']!r} {i['value']!r} {i.get('checked') or ''}" for i in self.visible()]
        (self.files / name).with_suffix(".txt").write_text("\n".join(lines))

    def tree(self, why):
        """The whole screen reader tree with the platform's raw facts, into the run's folder."""
        told = self.ask("view", quiet=True)
        (self.files / f"tree-{why}.json").write_text(json.dumps(told, indent=1, ensure_ascii=False))
        return told

    def visible(self):
        return self.ask("see", quiet=True)

    def texts(self):
        return [t for item in self.visible() for t in (item["name"], item["value"]) if t]

    def end(self):
        try:
            (self.files / "app.log").write_text("\n".join(self.ask("log", quiet=True)))
        except FriendError as error:
            self.recorder.write(self.name, "log", error=str(error))
        try:
            self.pipe.stdin.close()
            self.pipe.wait(30)
        except (OSError, subprocess.TimeoutExpired):
            self.pipe.kill()
            self.pipe.wait()
        self.said.close()
