# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The iPhone app in Apple's simulator, on a Mac.

Fingers, keys, pictures and the screen reader tree go through a small test program that runs inside the simulator (iphone/Driver.swift).
Everything else is `xcrun simctl`, as anybody with a Mac can do it by hand.
"""
import base64
import contextlib
import io
import json
import os
import re
import socket
import subprocess
import threading
import time
from pathlib import Path

import psutil
from PIL import Image

from driver import Common, NotSeen, run, tidy, waiting
from mac_sound import BUFFER, mix, settle
from played import Played

APP = "top.npcserver.slimm"
HOME = "com.apple.springboard"
PORT = int(os.environ.get("DRIVER_PORT", 29870))

# XCUIElement.ElementType, the ones a person tells apart.
ROLES = {9: "button", 14: "button", 16: "button", 40: "switch", 41: "switch", 12: "checkbox", 10: "radio", 33: "slider", 42: "link", 43: "img", 44: "img",
         45: "field", 49: "field", 50: "field", 52: "field", 54: "button"}
SECRET, ALERT, KEYBOARD, KEY = 50, 7, 19, 20
# What a person taps in a window of iOS itself, the best answer first.
YES = ["Allow While Using App", "Allow Full Access", "Allow Paste", "Allow", "Open", "OK"]
# What iOS lays over the app itself when an account is made: whether to keep the password, or to take one of its own.
LATER = ["Not Now", "Choose My Own Password"]
MOUTH, EARS, RATE = "BlackHole 2ch", "BlackHole 16ch", 16000
KEYS = {"Enter": "\n", "Backspace": "\u0008", "Tab": "\t"}


class Finger:
    """The line to the program inside the simulator."""

    def __init__(self, port=PORT):
        self.port = port

    def ask(self, what, within=60, **more):
        """The value of the answer. What XCTest complained about in a touch or while typing is an error too."""
        with waiting(f"the driver inside the phone to {what}"), socket.create_connection(("127.0.0.1", self.port), 5) as line:
            line.settimeout(within)
            line.sendall(json.dumps({"do": what, **more}).encode() + b"\n")
            try:
                said = b"".join(iter(lambda: line.recv(1 << 16), b""))
            except TimeoutError:
                raise NotSeen(f"{what}: the driver inside the phone did not answer in {within} s") from None
        told = json.loads(said or b'{"error": "the driver hung up"}')
        trouble = told.get("error") or "; ".join(told.get("troubles", []))
        if trouble:
            raise NotSeen(f"{what}: {trouble[:400]}")
        return told["value"]

    def there(self):
        try:
            return bool(self.ask("hello"))
        except (OSError, ValueError, NotSeen):
            return False


class Tape:
    """One of the Mac's sound devices, written down with the time of its first sample."""

    def __init__(self, device, path):
        self.path, self.start, self.last, self.count = path, None, 0.0, 0
        self.process = subprocess.Popen(["sox", "-q", "--buffer", str(BUFFER), "-t", "coreaudio", device, "-t", "raw", "-r", str(RATE), "-e", "signed", "-b", "16", "-c", "1", "-", *mix(device)],
                                        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE)
        self.thread = threading.Thread(target=self._drain, daemon=True)
        self.thread.start()

    def _drain(self):
        with self.path.open("wb") as out:
            while data := self.process.stdout.read1(1 << 14):
                out.write(data)
                self.count += len(data) // 2
                self.last = time.time()
                # Sound comes late now and then but never early, so the earliest reckoning is the right one.
                self.start = min(self.start or self.last, self.last - self.count / RATE)

    def stop(self):
        """Seconds that are missing in the recording."""
        self.process.terminate()
        self.process.wait()
        self.thread.join(5)
        return round(self.last - (self.start or self.last) - self.count / RATE, 3)


def simctl(*words, timeout=120, **more):
    try:
        with waiting(f"simctl {words[0]}"):
            return run("xcrun", "simctl", *words, timeout=timeout, **more).decode(errors="replace").strip()
    except subprocess.CalledProcessError as error:
        raise NotSeen(f"simctl {words[0]}: {error.stderr.decode(errors='replace').strip()[-400:]}") from None
    except subprocess.TimeoutExpired:
        raise NotSeen(f"simctl {words[0]}: no answer in {timeout} s") from None


def below(items, kind):
    """Where in the tree the things of one kind are, each with all that hangs below it."""
    at = 0
    while at < len(items):
        end = at + 1
        if items[at]["type"] == kind:
            while end < len(items) and items[end]["depth"] > items[at]["depth"]:
                end += 1
            yield items[at:end]
        at = end


class Driver(Common):
    picture_after = 12  # Reading a picture costs a slow Mac the processor the app needs to show what is waited for.

    def __init__(self):
        super().__init__()
        self.device = os.environ["IPHONE"]
        self.files = Path(os.environ.get("FILES", "."))
        self.finger = Finger()
        self.answered, self.looked, self.tapped, self.tapes, self.begin = [], 0.0, None, {}, time.monotonic()
        self.played, self.stopped = None, 0.0

    def simctl(self, what, *words, **more):
        return simctl(what, self.device, *words, **more)

    # A Mac this busy takes seconds for one look, so every wait grows with what the last look took.
    look_s, SLOWEST, MOST_MORE_S = 0, 6, 45

    def patience(self, seconds):
        """Capped, so that the story's own limit on an answer still holds."""
        return min(seconds * min(self.SLOWEST, max(1, self.look_s)), seconds + self.MOST_MORE_S)

    def locate(self, name=None, role=None, exact=False, nth=0, timeout=10, by="both"):
        return super().locate(name, role, exact, nth, self.patience(timeout), by)

    def do_find_any(self, names, timeout=10):
        return super().do_find_any(names, self.patience(timeout))

    def do_gone(self, name, role=None, exact=False, timeout=10):
        return super().do_gone(name, role, exact, self.patience(timeout))

    def _until(self, check, seconds, complaint):
        super()._until(check, self.patience(seconds), complaint)

    def do_reveal(self, name, role=None, drags=4):
        """While the keyboard is up, pushes the page up until the thing is in sight; tells how often."""
        for done in range(drags):
            if self.matches(name, role):
                return done
            board = next(below(self.tree(), KEYBOARD), None)
            if not board:
                return done
            # The strip above the keys (passwords, suggestions) is not in this measure, and a drag that starts on it moves nothing.
            top = board[0]["y"]
            self.do_drag(12, top * 0.6, 12, top * 0.6 - 200, speed=500)
            time.sleep(0.7)
        return drags

    # The app's life.
    def do_fresh(self, app):
        """The app newly installed, as on a phone that never had it: the app itself drops what an earlier install left in the keychain."""
        try:
            self.simctl("uninstall", APP, timeout=60)
        except NotSeen:  # Once more, for a busy phone; an app that stays would not be a new one.
            self.simctl("uninstall", APP, timeout=60)
        with contextlib.suppress(NotSeen):  # iOS may have forgotten the app's permissions already.
            self.simctl("privacy", "reset", "all", APP, timeout=30)
        self.do_install(app)

    def do_install(self, app):
        """Over the one that is there, which is what an update does."""
        self.simctl("install", app, timeout=240)

    def do_start(self):
        """A tap on the icon: starts the app, or brings the running one to the front. Slow machines need minutes for the first start."""
        return simctl("launch", f"--stdout={self.files}/app.out", f"--stderr={self.files}/app.err", self.device, APP, timeout=240)

    do_foreground = do_start

    def do_stop(self, hard=False):
        self.simctl("terminate", APP)

    def pid(self):
        """The simulated phone's programs are ordinary programs of the Mac, so the Mac is asked first; the phone itself may be slow to tell."""
        for program in psutil.process_iter(["exe"]):
            if f"/{self.device}/" in (program.info["exe"] or "") and program.info["exe"].endswith("/Runner.app/Runner"):
                return program.pid
        for line in self.simctl("spawn", "launchctl", "list", timeout=20).splitlines():
            if f"UIKitApplication:{APP}[" in line and line.split()[0].isdigit():
                return int(line.split()[0])
        return None

    def do_alive(self):
        return self.pid() is not None

    def programs(self):
        return [number for number in [self.pid()] if number]

    def do_shown(self):
        """Whether the app is what one sees on the phone."""
        return int(self.finger.ask("state", app=APP)) == 4  # XCUIApplication.State.runningForeground

    # Seeing.
    def tree(self, app=APP):
        return self.finger.ask("tree", app=app)

    def elements(self, every=False):
        """The app's own things as a person sees them; `every` also gives the nameless ones, the keyboard and what lies outside the screen."""
        if time.monotonic() - self.looked > 5:
            self.answer_windows()
        begin = time.monotonic()
        tree = self.tree()
        self.look_s = time.monotonic() - begin
        for offer in [item for item in tree if tidy(item["label"]) in LATER and ROLES.get(item["type"]) == "button"][:1]:
            self.say_yes([offer], offer)
            tree = self.tree()
        keyboard = next(below(tree, KEYBOARD), [])
        keys = {id(item) for item in keyboard}
        wide, high = tree[0]["w"], tree[0]["h"]
        found = []
        for raw in tree:
            item = self._item(raw, tree, keyboard)
            middle = (raw["x"] + raw["w"] / 2, raw["y"] + raw["h"] / 2)
            seen = raw["w"] >= 1 and raw["h"] >= 1 and 0 <= middle[0] <= wide and 0 <= middle[1] <= high and raw["type"] not in (2, 4)
            if every:
                found.append({**item, "depth": raw["depth"], "raw": raw})
            elif seen and id(raw) not in keys and not covered(raw, keyboard) and (item["name"] or item["value"] or item["role"] == "field"):
                found.append(item)
        return found

    def _item(self, raw, tree, keyboard):
        role = ROLES.get(raw["type"], "text")
        value = raw.get("value", "")
        if raw["type"] == SECRET:
            value = ""
        name = raw["label"] or raw["title"] or (raw.get("hint", "") if role == "field" else "")
        # Without word from XCTest the field is the one that was tapped before the keyboard came.
        focus = raw["focus"] if "focus" in raw else bool(keyboard) and self.tapped is not None and inside(self.tapped, raw)
        checked = raw["selected"] or (role in ("switch", "checkbox", "radio") and value in ("1", "true"))
        return {"role": role, "name": name, "value": value if role in ("field", "slider") else "", **{side: raw[side] for side in "xywh"},
                "enabled": raw["enabled"], "focused": role == "field" and focus, "checked": "true" if checked else ""}

    def answer_windows(self):
        """A window of iOS itself, as for the microphone: a person says yes and goes on. What was asked and answered is kept."""
        for window in below(self.tree(HOME), ALERT):
            buttons = {tidy(item["label"]): item for item in window if ROLES.get(item["type"]) == "button"}
            self.say_yes(window, next((buttons[name] for name in YES if name in buttons), None))
        self.looked = time.monotonic()  # From the end, or a slow look at iOS would come before every look at the app.

    def say_yes(self, window, button):
        self.answered.append({"t": time.time(), "window": [item["label"] for item in window if item["label"]][:6], "button": button and button["label"]})
        if button:
            time.sleep(0.7)  # It slides in.
            self.finger.ask("tap", x=button["x"] + button["w"] / 2, y=button["y"] + button["h"] / 2)
            time.sleep(1)

    def do_answered(self):
        self.answer_windows()
        return self.answered

    def screen(self):
        top = self.tree()[0]
        return {"width": top["w"], "height": top["h"], "scale": round(self.whole_picture().width / top["w"], 2)}

    def whole_picture(self):
        """Every pixel of the screen, three for each point."""
        return Image.open(io.BytesIO(base64.b64decode(self.finger.ask("picture"))))

    def picture(self):
        whole = self.whole_picture()
        return whole.resize(self.points(whole)).convert("RGB")

    def points(self, whole):
        """The size of the screen in the points that the tree and the fingers count in."""
        scale = 3 if whole.width > 1000 or whole.height > 2000 else 2
        return whole.width // scale, whole.height // scale

    def do_shot(self, path, width=None, quality=60):
        whole = self.whole_picture()
        small = whole.resize((whole.width // 2, whole.height // 2)).convert("RGB")
        small.save(path, quality=quality)
        return list(small.size)

    # Doing. Touches go to the home screen program, which sees all of them: asked through the app, XCTest first waits until nothing moves in it.
    def click(self, x, y, button=1, hold=0.05):
        """The right button of a mouse is a long press here."""
        self.tapped = (x, y)
        self.finger.ask("tap", x=x, y=y, **({"hold": max(hold, 0.8)} if button == 3 or hold > 0.3 else {}))

    def do_drag(self, x, y, x2, y2, hold=0.05, speed=800):
        self.finger.ask("drag", x=x, y=y, x2=x2, y2=y2, hold=hold, speed=speed)

    def do_scroll(self, dy, x=None, y=None):
        """Down the page for a positive dy, as with a wheel: the finger goes the other way."""
        top = self.tree()[0]
        x, y = x or top["w"] / 2, y or top["h"] / 2
        self.do_drag(x, y + dy / 2, x, y - dy / 2)

    def do_type(self, text, delay=0.02):
        try:
            self.finger.ask("type", app=APP, text=text, within=120)
        except NotSeen as error:
            if "focus" not in str(error):
                raise
            self.type_on_screen(text)

    def type_on_screen(self, text):
        """Key by key on the keyboard one sees, for when XCTest does not believe that a field has the cursor."""
        for sign in text:
            for turn in (None, "shift", "numbers", "more", "letters"):
                keys = {item["label"]: item for board in below(self.tree(), KEYBOARD) for item in board if item["type"] in (KEY, 9)}
                name = {" ": "space", "\n": "Return"}.get(sign, sign)
                if turn is None and name not in keys:
                    continue
                wanted = keys.get(name if turn is None or name in keys else turn)
                if wanted:
                    self.finger.ask("tap", x=wanted["x"] + wanted["w"] / 2, y=wanted["y"] + wanted["h"] / 2)
                if wanted and wanted["label"] == name:
                    break
            else:
                raise NotSeen(f"no key for {sign!r} on the keyboard")

    def do_key(self, key):
        if key in ("Escape", "Back"):
            # An iPhone has no such key: the finger comes in from the left edge.
            top = self.tree()[0]
            self.do_drag(1, top["h"] / 2, top["w"] * 0.8, top["h"] / 2, speed=600)
        else:
            self.do_type(KEYS[key])

    def copy(self, text):
        self.simctl("pbcopy", input=text.encode())

    def do_clipboard(self):
        return self.simctl("pbpaste")

    def do_paste(self, text, **what):
        """As on a phone: hold the finger on the field, then tap Paste. Without a Paste to tap a person types it; the answer tells which it was."""
        self.copy(text)
        self.do_tap(**what)
        time.sleep(0.5)
        for _ in range(2):
            self.do_tap(hold=0.8, **what)
            try:
                self.do_tap(name="Paste", exact=True, by="tree", timeout=4)
                return "pasted"
            except NotSeen:
                continue
        self.do_fill(text, **what)
        return "typed, no Paste to tap"

    def do_paste_file(self, path):
        """Puts a picture where the phone keeps its photos; the script then picks it as a person would."""
        self.simctl("addmedia", path, timeout=240)

    def do_open(self, url):
        """A tap on a link in another app."""
        self.simctl("openurl", url)

    def do_push(self, payload):
        """A notification with the shape Apple's service would bring. The way through that service is not part of it."""
        file = self.files / "push.apns"
        file.write_text(json.dumps(payload))
        return self.simctl("push", APP, str(file))

    voices = ()

    # Sound: the simulator takes the Mac's own devices, two silent wires (BlackHole): MOUTH is its microphone, and EARS gets what the app plays.
    def do_say(self, path):
        self.voices = [*settle(self.voices), subprocess.Popen(["sox", "-q", path, "-t", "coreaudio", MOUTH], stdin=subprocess.DEVNULL)]
        return time.time()

    def do_record(self, folder):
        self.do_record_stop()
        self.folder = Path(folder)
        self.folder.mkdir(parents=True, exist_ok=True)
        self.played = self.played or Played(self.files / "app.err")
        self.tapes = {"ears": Tape(EARS, self.folder / "ears.s16"), "mouth": Tape(MOUTH, self.folder / "mouth.s16")}

    def do_record_stop(self):
        if not self.tapes:
            return {}
        self.voices = settle(self.voices)
        missing = {name: tape.stop() for name, tape in self.tapes.items()}
        starts = {name: tape.start for name, tape in self.tapes.items()}
        (self.folder / "sound.json").write_text(json.dumps({"rate": RATE, "starts": starts, "missing_s": missing}))
        self.tapes, self.stopped = {}, time.time()
        return starts

    def do_handed(self):
        """The call's sound leaves the app through the phone's voice unit, which the simulator may not bring to EARS."""
        return self.played.since(self.stopped) if self.played else None

    def close(self):
        """A friend that ends in the middle of a call leaves no recording behind."""
        self.do_record_stop()

    # The phone itself.
    def do_home(self):
        self.finger.ask("home")

    do_background = do_home

    def do_lock(self):
        self.finger.ask("lock")
        self._until(self.do_locked, 10, "the phone did not lock")

    def do_unlock(self):
        for _ in range(3):
            self.finger.ask("home")
            time.sleep(1.5)
            if not self.do_locked():
                return
        raise NotSeen("the phone did not unlock")

    def do_locked(self):
        told = self.simctl("spawn", "notifyutil", "-g", "com.apple.springboard.lockstate", timeout=30)
        return bool(int(re.search(r"(\d+)\s*$", told)[1]))

    def do_turn(self):
        """On its side and back."""
        upright = int(self.finger.ask("hello")) in (0, 1)
        self.finger.ask("turn", to=3 if upright else 1)
        time.sleep(1.5)

    def do_look_like(self, appearance=None, letters=None):
        """light or dark, and the letter size of the system settings, such as extra-extra-large."""
        if appearance:
            self.simctl("ui", "appearance", appearance)
        if letters:
            self.simctl("ui", "content_size", letters)

    def do_log(self):
        """What the app wrote, which windows iOS showed, and what iOS noted about the app."""
        lines = [f"answered {a}" for a in self.answered]
        for name in ("app.out", "app.err"):
            if (self.files / name).exists():
                lines += (self.files / name).read_text(errors="replace").splitlines()[-3000:]
        try:
            lines += self.simctl("spawn", "log", "show", "--style", "compact", "--last", f"{int(time.monotonic() - self.begin) // 60 + 1}m", "--predicate", 'process == "Runner"', timeout=60).splitlines()[-4000:]
        except (subprocess.SubprocessError, NotSeen) as error:
            lines.append(f"iOS gave no log: {error}")
        return lines


def inside(spot, item):
    return item["x"] <= spot[0] <= item["x"] + item["w"] and item["y"] <= spot[1] <= item["y"] + item["h"]


def covered(item, keyboard):
    """Behind the keyboard nothing can be seen or tapped."""
    return bool(keyboard) and keyboard[0]["h"] > 100 and inside((item["x"] + item["w"] / 2, item["y"] + item["h"] / 2), keyboard[0])
