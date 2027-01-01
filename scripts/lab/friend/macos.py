# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The Mac app on the screen of a rented Mac. Things are found in the tree that macOS gives a screen reader; the pointer and the keys are the system's own input events."""
import os
import plistlib
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from collections import Counter
from pathlib import Path

import psutil
from PIL import Image

import eyes
import mac_api
import mac_fill
import mac_first
import mac_tree
from driver import Common, NotSeen, run
from mac_input import Hand, combination
from mac_questions import Questions
from mac_sound import Sound

APP = Path(os.environ.get("LAB_APP", "/Applications/slim-m.app"))
NAME, IDENTITY = "slimm_app", "top.npcserver.slimm"
KEPT = Path.home() / "Library/Containers" / IDENTITY / "Data"
HOLDS = ("Library/Application Support", "Library/Caches", "Library/HTTPStorages", "Library/Preferences", "Library/Saved Application State", "Documents", "tmp")
WIDE = 500  # The start picture is narrower than this, the app never is.
NO_UPDATES = "SLIMM_NO_UPDATE_CHECK=1"  # The app would else fetch a newer one behind its start picture, and stay there.


def forget():
    """Makes the app as new as on the day it was bought: all that it kept goes."""
    for folder in (KEPT / hold for hold in HOLDS):
        for one in folder.iterdir() if folder.is_dir() else ():
            shutil.rmtree(one) if one.is_dir() and not one.is_symlink() else one.unlink()
    subprocess.run(["killall", "cfprefsd"], capture_output=True)  # It would write the old settings back.
    while subprocess.run(["security", "delete-generic-password", "-s", "flutter_secure_storage_service"], capture_output=True).returncode == 0:
        pass


class Driver(Common):
    reader = True  # The probe switches it off, to see the app as it is without a screen reader.

    def __init__(self):
        super().__init__()
        self.hand, self.sound, self.questions = Hand(mac_api), Sound(), Questions(mac_api, self)
        self.folder = Path(tempfile.mkdtemp(prefix="lab-mac-"))
        self.pid = self.app = self.pattern = self.native = None
        self.log, self.since, self.asked_at = self.folder / "app.log", time.time(), 0
        self.size = mac_api.enlarge(1280, 800)
        self.refused_to = 0

    # The app's life.
    def do_start(self, width=None, height=None, fresh=True, path=None):
        """Opens the app as a double click does, so that every question of the system is asked in the app's own name."""
        self.path = Path(path) if path else getattr(self, "path", APP)
        if self._find():
            self.do_stop(hard=True)  # Left over from a helper that was ended.
        if fresh:
            forget()
        run("open", "-F", "-a", self.path, "--env", f"LAB_NUMBER={self.number}", "--env", NO_UPDATES, "--stdout", self.log, "--stderr", self.log)
        self._until(self._find, 60, "the app does not start")
        self.app = mac_api.app(self.pid)
        shown = self._settled()
        refused = mac_api.put(self.app, "AXEnhancedUserInterface", True) if self.reader else "left off"  # What VoiceOver sets when it begins to read an app.
        begin = time.monotonic()
        while self.reader and sum(i["role"] == "button" for i in self.elements()) <= 3 and time.monotonic() < begin + 15:  # The window's own three are always there.
            time.sleep(0.2)
        tree = {"refused": refused, "things": len(self.elements()), "after s": round(time.monotonic() - begin, 1)}
        self._place(0, 25)
        if width:
            self.do_size(width, height)
        return {"version": self.do_version(), "screen": self.size, "window": self.app_box(), "windows since the start": shown, "tree": tree, "rights of this helper": mac_api.rights()}

    def _settled(self, still=3, most=60):
        """The first window comes from the app's building plan and is wide, then the small start picture, then the real one: only what stands still counts. Tells them all."""
        begin, since, line = time.monotonic(), 0, []
        while True:
            self.questions.answer()
            now = round(time.monotonic() - begin, 2)
            mine = [[w["w"], w["h"]] for w in mac_api.windows() if w["pid"] == self.pid and w["layer"] == 0]
            if not line or line[-1][1] != mine:
                line.append([now, mine])
                since = now
            if not self.do_alive():
                raise NotSeen(f"the app ended by itself {now} s after its start; its windows by seconds: {line}")
            if self._window() and now >= since + still:
                return line
            if now > most:
                raise NotSeen(f"no window of the app that stays; its windows by seconds: {line}")
            time.sleep(0.03)

    def do_version(self):
        path = self.path / "Contents/Info.plist"
        return plistlib.loads(path.read_bytes())["CFBundleShortVersionString"] if path.exists() else None

    def _find(self):
        within = str(self.path / "Contents")
        for one in psutil.process_iter(["pid", "name", "exe"]):
            if one.info["name"] == NAME and (one.info["exe"] or "").startswith(within):
                self.pid = one.info["pid"]
                return True
        return False

    def do_alive(self):
        return bool(self.pid) and psutil.pid_exists(self.pid) and psutil.Process(self.pid).status() != psutil.STATUS_ZOMBIE

    def do_stop(self, hard=False):
        """Command and Q as a person ends it; tells `stuck` when that was not enough."""
        if not self.pid:
            return None
        if not hard and self.do_alive():
            self.do_key("Control+q")
        end, told = time.monotonic() + (0 if hard else 10), "ended"
        while self.do_alive():
            if time.monotonic() > end:
                os.kill(self.pid, signal.SIGKILL)
                told = "killed" if hard else "stuck"
                end += 10
            time.sleep(0.2)
        self.pid = self.app = None
        return told

    def do_close_to_tray(self, on):
        """Writes the choice where the app keeps it; only an app that is not running reads it at its next start."""
        kept, key = KEPT / "Library/Preferences" / IDENTITY, "flutter.slimm.desktop.close_to_tray"
        run("defaults", "write", kept, key, "-bool", "YES" if on else "NO")
        return run("defaults", "read", kept, key).decode().strip()

    def programs(self):
        return [self.pid] if self.pid else []

    def close(self):
        self.sound.stop()
        self.do_stop()
        mac_first.end_native(self)
        if self.pattern:
            self.pattern.terminate()
        shutil.rmtree(self.folder, ignore_errors=True)

    # Windows.
    def _windows(self):
        return [w for w in mac_api.windows() if w["pid"] == self.pid and w["w"] >= WIDE]

    def _window(self):
        return next(iter(self._windows()), None)

    def _main(self):
        """The window as the tree knows it, to be moved and sized."""
        found = [w for w in mac_api.get(self.app, "AXWindows") or [] if (mac_api.get(w, "AXSize") or (0,))[0] >= WIDE]
        if not found:
            raise NotSeen("the app has no window")
        return found[0]

    def _place(self, x, y):
        mac_api.put(self._main(), "AXPosition", (x, y))
        time.sleep(0.5)

    def do_size(self, width, height):
        """Tells the size the window really took: the app has a smallest size, and the screen a largest."""
        self._place(0, 25)
        mac_api.put(self._main(), "AXSize", (width, height))
        time.sleep(1.5)
        return [round(v) for v in mac_api.get(self._main(), "AXSize")]

    def do_shown(self):
        return bool(self._window())

    def do_background(self):
        """Command and H, which hides the app."""
        self.do_key("Control+h")
        self._until(lambda: not self._window(), 5, "the app does not hide")

    def do_foreground(self):
        if not self.do_alive():
            raise NotSeen("the app has ended")  # Opening it now would begin a new one that this helper does not know.
        run("open", "-a", self.path)
        self._until(self._window, 10, "the app does not come back")
        time.sleep(1)

    def _to_front(self):
        """Keys go to the window in front, so that must be the app's."""
        front = next((w for w in mac_api.windows() if w["layer"] == 0), None)
        if front and front["pid"] != self.pid:
            self.do_foreground()

    # Seeing.
    def elements(self, every=False):
        if not self.app or not self.do_alive():
            raise NotSeen("the app does not run")
        if time.monotonic() > self.asked_at + 1:
            self.questions.answer()
            self.asked_at = time.monotonic()
        focus = mac_api.get(self.app, "AXFocusedUIElement")
        found = mac_tree.walk(mac_api.get(self.app, "AXWindows") or [], mac_api.attributes, lambda one: bool(mac_api.get(one, "AXFocused")) or one == focus, every)
        box = self.app_box()
        return found if every or not box else mac_tree.inside(found, box)

    def matches(self, name=None, role=None, exact=False, seen=None):
        """The tree gives text fields no name of their own (Flutter leaves it out on a Mac), so those are told apart by their label in the tree, or else by the words a person sees."""
        seen = self.seen() if seen is None else seen
        found = super().matches(name, role, exact, seen)
        if found or role != "field" or not name or self.by_picture:
            return found
        fields = [i for i in seen if i["role"] == "field" and not i["name"]]
        if not fields:
            return []
        return mac_tree.by_label(fields, seen, name) or mac_tree.by_hint(fields, self.words(), name) or self._read_alone(fields, name) or mac_tree.by_row(fields, seen, name)

    def field_words(self, fields, scale=2):
        picture = self.picture()
        return [w for f in fields for w in eyes.words(picture, (round(f["x"]), round(f["y"]), round(f["x"] + f["w"]), round(f["y"] + f["h"])), scale)]

    def _read_alone(self, fields, name):
        """Pale words are lost in a picture of the whole window, and the reader drops some of them at one size but not at another."""
        for scale in (2, 3):
            if found := mac_tree.by_hint(fields, self.field_words(fields, scale), name):
                return found
        return []

    def picture(self):
        path = self.folder / "screen.png"
        run("screencapture", "-x", "-t", "png", path)
        with Image.open(path) as image:
            image.load()
        wide, high = mac_api.display()
        return image if image.width == wide else image.resize((wide, high))

    def screen(self):
        left, top, right, bottom = self.app_box() or (0, 0, *mac_api.display())
        return {"width": right - left, "height": bottom - top, "x": left, "y": top, "scale": 1}

    def app_box(self):
        window = self._window() if self.pid else None
        if not window:
            return None
        wide, high = mac_api.display()
        return max(0, round(window["x"])), max(0, round(window["y"])), min(wide, round(window["x"] + window["w"])), min(high, round(window["y"] + window["h"]))

    def do_around(self):
        """What else is on the screen, and what the system has asked so far."""
        return {"windows": mac_api.windows(), "asked": self.questions.told, "sizes the screen has": mac_api.displays()}

    # Doing.
    def click(self, x, y, button=1, hold=0.05):
        over = next((w for w in mac_api.windows() if w["layer"] < 1000 and w["x"] <= x < w["x"] + w["w"] and w["y"] <= y < w["y"] + w["h"]), None)
        self.hand.click(x, y, button == 3, hold)
        return {} if over and over["pid"] == self.pid else {"under": over and over["owner"]}

    # The first click into a window that is not the active one.
    def do_stage(self, active, native=False):
        return mac_first.stage(self, active, native)

    def do_once(self, x, y, move, hold):
        self.hand.click(x, y, hold=hold, move=move)

    def do_native(self, kind):
        return mac_first.open_native(self, kind)

    def do_native_heard(self):
        return mac_first.heard(self)

    def do_native_end(self):
        mac_first.end_native(self)

    def do_other_window(self):
        mac_first.other_window(self)

    def do_hover(self, **what):
        item = self.locate(**what)
        mac_api.pointer("move", item["x"] + item["w"] / 2, item["y"] + item["h"] / 2)

    def do_type(self, text, delay=0.02):
        self._to_front()
        self.hand.type(text, delay)

    def do_key(self, key):
        self._to_front()
        held, code = combination(key)
        self.hand.press(code, held)

    def do_scroll(self, dy, x=None, y=None):
        left, top, right, bottom = self.app_box()
        mac_api.pointer("move", x or (left + right) / 2, y or (top + bottom) / 2)
        mac_api.wheel(-dy)

    def do_fill(self, text, secret=False, delay=0.02, **what):
        return mac_fill.fill(self, text, secret, delay, what)

    def copied(self, deselect=True):
        """What the field with the cursor holds, taken as a person takes it. The arrow key moves the focus when no field has it."""
        self.copy("")
        self.do_key("Control+a")
        self.do_key("Control+c")
        time.sleep(0.5)
        held = self.do_clipboard()
        if deselect and held:
            self.do_key("ArrowRight")
        return held

    def copy(self, text):
        subprocess.run(["pbcopy"], input=text.encode(), check=True, env={**os.environ, "LANG": "en_US.UTF-8"})

    def do_clipboard(self):
        """macOS may first ask whether what another program copied may be read here."""
        with subprocess.Popen(["pbpaste"], stdout=subprocess.PIPE, env={**os.environ, "LANG": "en_US.UTF-8"}) as reading:
            for _ in range(15):
                try:
                    return reading.communicate(timeout=1)[0].decode()
                except subprocess.TimeoutExpired:
                    self.questions.answer()
            reading.kill()
        raise NotSeen("the clipboard could not be read")

    def do_paste(self, text, **what):
        """A paste that leaves the field's own words standing is told, and the text is then typed."""
        spot = self.locate(**what)
        super().do_paste(text, **what)
        time.sleep(1)
        if not self._read_alone([spot], what["name"]):
            return "pasted"
        self.do_fill(text, **what)
        return "typed, the paste left the field empty"

    def do_paste_file(self, path):
        if not mac_api.copy_png(Path(path).read_bytes()):
            raise RuntimeError("the picture did not get onto the clipboard")
        self.do_key("Control+v")

    def do_show_pattern(self):
        """A window of another program with the lab's clock pattern, below the app, for sharing the screen."""
        if not self.pattern or self.pattern.poll() is not None:
            mac_first.other_window(self)
            self.do_foreground()

    # Sound.
    def do_say(self, path):
        return self.sound.say(path)

    def do_record(self, folder):
        self.sound.record(Path(folder))

    def do_record_stop(self):
        return self.sound.stop()

    def do_refused(self):
        """The semantics updates that the engine refused since the last question, by its words."""
        text = self.log.read_text(errors="replace") if self.log.exists() else ""
        begin = self.refused_to if self.refused_to <= len(text) else 0  # A new start may begin the file anew.
        self.refused_to = len(text)
        return dict(Counter(line.split("ui::AXTree, error: ")[1] for line in text[begin:].splitlines() if "ui::AXTree, error: " in line))

    def do_pid(self):
        return self.pid if self.do_alive() else None

    def do_log(self):
        """What the app wrote, and what macOS wrote down about it."""
        own = self.log.read_text(errors="replace").splitlines() if self.log.exists() else []
        begin = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(self.since))
        try:
            system = run("log", "show", "--start", begin, "--process", NAME, "--style", "compact", timeout=75).decode(errors="replace").splitlines()
        except (subprocess.SubprocessError, OSError) as error:
            system = [f"macOS' own log could not be read: {type(error).__name__}"]
        return [*own, f"-- macOS about the app, the last of {len(system)} lines", *system[-3000:]]
