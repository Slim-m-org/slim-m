#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A stand-in for simulator, driver and sound wires, to try iphone.py and the story on a PC that has no Xcode.

    stand_in.py serve <folder>    then run the story with <folder>/bin first in PATH and IPHONE=stand-in

The web app in a phone-sized Chrome answers in the words of Driver.swift. <folder>/bin gets an `xcrun` and a `sox` that
ask this program. What only an installed app has, the two pages where the Space is named and the strip of photos, is made up here. Nothing seen this way counts for the iPhone.
"""
import base64
import json
import os
import shutil
import signal
import socket
import sys
import time
from pathlib import Path
from urllib.parse import parse_qs, urlparse

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
PORT = int(os.environ.get("DRIVER_PORT", 29870))
WIDE, HIGH = 402, 874
TYPES = {"button": 9, "field": 49, "text": 48, "img": 43, "link": 42, "checkbox": 12, "switch": 40, "slider": 33, "radio": 10, "heading": 48, "tab": 9}
STRIP = [(9, "Attach photo", (10, 560, 90, 90)), (9, "Close photo strip", (330, 500, 44, 44))]
FIRST = [("button", "I have an invite", 600), ("button", "Connect to a Space", 660)]


def ask(what, **more):
    with socket.create_connection(("127.0.0.1", PORT), 5) as line:
        line.settimeout(120)
        line.sendall(json.dumps({"do": what, **more}).encode() + b"\n")
        told = json.loads(b"".join(iter(lambda: line.recv(1 << 16), b"")))
    if "error" in told:
        sys.exit(told["error"])
    return told["value"]


class Phone:
    def __init__(self):
        import web
        self.web, self.clipboard, self.photos, self.locked, self.away, self.sound = web, "", [], False, False, {}
        self.reset()

    def reset(self):
        self.browser, self.page, self.field, self.paste, self.chooser = None, "first", "", False, None

    # What Driver.swift answers.
    def tree(self, app):
        top = {"type": 2, "label": "slim-m", "id": "", "title": "", "depth": 0, "x": 0, "y": 0, "w": WIDE, "h": HIGH, "enabled": True, "selected": False}
        if app != "top.npcserver.slimm":
            return [top]
        if self.page == "app":
            items = [(TYPES.get(i["role"], 1) if i["raw"].get("type") != "password" else 50, i["name"], i["value"], (i["x"], i["y"], i["w"], i["h"]), i["enabled"], i["focused"], i["checked"] == "true")
                     for i in self.browser.elements(every=True)] + [(kind, name, "", box, True, False, False) for kind, name, box in STRIP if self.chooser]
        elif self.page == "first":
            items = [(TYPES[role], name, "", (20, y, 362, 48), True, False, False) for role, name, y in FIRST]
        else:
            items = [(49, "Invite code" if self.page == "invite" else "chat.example", self.field, (20, 300, 362, 48), True, True, False), (9, "Continue", "", (20, 360, 362, 48), True, False, False)]
            items += [(54, "Paste", "", (40, 250, 60, 36), True, False, False)] if self.paste else []
        return [top] + [{"type": kind, "label": name, "id": "", "title": "", "value": value, "depth": 1, **dict(zip("xywh", box)), "enabled": enabled, "selected": chosen, "focus": focus}
                        for kind, name, value, box, enabled, focus, chosen in items]

    def tap(self, x, y, hold=0.05, **_):
        if self.page == "app" and self.chooser and y > 500:
            if x < 200:
                self.chooser.set_files(self.photos[-1])
            else:
                self.chooser = None
        elif self.page == "app":
            # Else the page's hidden text field keeps what is typed after a tap on a button to itself.
            self.browser.page.evaluate("document.activeElement?.blur()")
            self.touch([(x, y)], hold)
        elif self.page == "first":
            self.page = "invite" if y < 655 else "connect"
        elif self.paste and y < 290:
            self.field, self.paste = self.clipboard, False
        elif y < 350:
            self.paste = hold > 0.4
        else:
            self.go_in()

    def drag(self, x, y, x2, y2, speed=800, **_):
        steps = max(4, int(((x2 - x) ** 2 + (y2 - y) ** 2) ** 0.5 / speed * 60))
        self.touch([(x + (x2 - x) * n / steps, y + (y2 - y) * n / steps) for n in range(steps + 1)], 0.016)

    def touch(self, way, wait):
        for n, (x, y) in enumerate(way):
            self.line.send("Input.dispatchTouchEvent", {"type": "touchMove" if n else "touchStart", "touchPoints": [{"x": x, "y": y}]})
            self.browser.page.wait_for_timeout(wait * 1000)
        self.line.send("Input.dispatchTouchEvent", {"type": "touchEnd", "touchPoints": []})

    def go_in(self):
        invited, address = self.page == "invite", self.field
        self.page = "app"
        self.browser = self.web.Driver()
        self.browser.do_start(address if invited else f"{address}/app/", width=WIDE, height=HIGH, phone=True)
        self.line = self.browser.context.new_cdp_session(self.browser.page)
        self.browser.page.on("filechooser", lambda chooser: setattr(self, "chooser", chooser))
        if invited:
            self.browser.do_tap(name="Open in browser")
            self.browser.do_reader()

    def type(self, text, **_):
        self.browser.do_type(text) if self.page == "app" else setattr(self, "field", self.field + text)

    def picture(self):
        import io
        from PIL import Image
        whole = io.BytesIO()
        (self.browser.picture() if self.page == "app" else Image.new("RGB", (WIDE, HIGH), "white")).resize((WIDE * 3, HIGH * 3)).save(whole, "PNG")
        return base64.b64encode(whole.getvalue()).decode()

    # What simctl and sox do.
    def simctl(self, verb, device, words, said):
        if verb == "uninstall":
            if self.browser:
                self.browser.close()
            self.reset()
        elif verb == "launch":
            self.away = False
        elif verb == "pbcopy":
            self.clipboard = said
        elif verb == "pbpaste":
            return self.browser.do_clipboard() if self.page == "app" else self.clipboard
        elif verb == "openurl":
            asked = parse_qs(urlparse(words[0]).query)
            self.page, self.field = "invite", f"{asked['server'][0]}/invite/{asked['code'][0]}"
            self.go_in()
        elif verb == "addmedia":
            self.photos.append(words[0])
        elif verb == "spawn" and "launchctl" in words:
            return f"{os.getpid()} 0 UIKitApplication:top.npcserver.slimm[1]"
        elif verb == "spawn" and "notifyutil" in words:
            return f"com.apple.springboard.lockstate {int(self.locked)}"
        elif verb == "spawn" and "log" in words:
            return "\n".join(self.browser.do_log() if self.browser else [])
        return ""

    def tape(self, on):
        if on and not self.sound:
            self.sound = {"on": self.browser.page.evaluate("labMedia.record()")}
        elif not on:
            if "on" in self.sound:
                self.sound = {name: kept["data"] for name, kept in self.browser.page.evaluate("labMedia.stop()").items()}
            told, self.sound = dict(self.sound), {} if self.sound.pop("half", None) else {**self.sound, "half": True}
            return told

    def answer(self, what, **more):
        if what == "hello":
            return "1"
        if what == "state":
            return "3" if self.away else "4"
        if what in ("home", "lock"):
            self.locked, self.away = what == "lock", True
        elif what in ("tree", "tap", "drag", "type", "picture", "simctl", "tape"):
            told = getattr(self, what)(**more)
            return True if told is None else told
        elif what == "say":
            self.browser.do_say(more["path"])
        return True


def serve(folder):
    made = Path(folder).resolve() / "bin"
    made.mkdir(parents=True, exist_ok=True)
    for name in ("xcrun", "sox"):
        (made / name).write_text(f"#!/bin/sh\nexec '{sys.executable}' '{Path(__file__).resolve()}' {name} \"$@\"\n")
        (made / name).chmod(0o755)
    phone, door = Phone(), socket.create_server(("127.0.0.1", PORT))
    print("the stand-in listens", flush=True)
    while True:
        line, _ = door.accept()
        with line, line.makefile("rwb") as both:
            said = json.loads(both.readline() or b"{}")
            try:
                told = {"value": phone.answer(said.pop("do", "hello"), **said), "troubles": []}
            except Exception as error:  # The driver answers with the trouble too, and lives on.
                told = {"error": f"{type(error).__name__}: {error}"}
            both.write(json.dumps(told).encode() + b"\n")


def sox(words):
    """Says a file, or keeps still until it is told to end and then gives all that was heard."""
    if "-" not in words:  # Only a recording writes to the pipe.
        ask("say", path=words[1])
        return
    ask("tape", on=True)

    def end(*_):
        sys.stdout.buffer.write(base64.b64decode(ask("tape", on=False).get("ears" if any("16ch" in word for word in words) else "mouth", "")))
        sys.stdout.buffer.flush()
        os._exit(0)
    signal.signal(signal.SIGTERM, end)
    while True:
        time.sleep(1)


if __name__ == "__main__":
    if sys.argv[1] == "serve":
        serve(sys.argv[2])
    elif sys.argv[1] == "sox":
        sox(sys.argv[2:]) if "coreaudio" in sys.argv else os.execv(shutil.which("sox", path="/usr/bin:/bin"), sys.argv[1:])
    else:
        what, *words = sys.argv[3:]
        if what == "launch":  # Its options come before the device, and nobody else's do.
            words = [word for n, word in enumerate(words) if not (word.startswith("--std") and all(w.startswith("--") for w in words[:n]))]
        device, *words = words
        if device != "stand-in":
            sys.exit(f"Invalid device: {device}")
        print(ask("simctl", verb=what, device=device, words=words, said=sys.stdin.read() if what == "pbcopy" else ""))
