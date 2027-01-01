# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The interface every platform shares. A platform fills in elements(), picture(), the raw pointer and keys, and the app's life."""
import contextlib
import os
import re
import subprocess
import time

import psutil
from PIL import ImageOps

import eyes
import pattern


class NotSeen(Exception):
    pass


WAITING = []  # What the helper is blocked on just now, the outermost first; agent.py tells it to the script.


@contextlib.contextmanager
def waiting(what):
    WAITING.append((what, time.monotonic()))
    try:
        yield
    finally:
        WAITING.pop()


def looks(seconds):
    """Turns for one look each. The last is one that began after the time was up: a single slow look must not decide that something is not there."""
    end = time.monotonic() + seconds
    while True:
        begun = time.monotonic()
        yield
        if begun > end:
            return


def tidy(text):
    return re.sub(r"\s+", " ", text or "").strip()


class Common:
    by_picture = False
    picture_after = 2  # Seconds without a find in the tree before the picture is read too.
    number = int(os.environ.get("NUMBER", 0))  # Told by this friend's camera pattern.

    def __init__(self):
        self.places = {}  # Where each friend's camera pattern was seen last.

    # What a platform has to bring.
    def elements(self):
        """Everything the screen reader interface offers: role, name, value, x, y, w, h, enabled, focused."""
        raise NotImplementedError

    def picture(self):
        """The screen as a PIL image, one pixel for each point that elements() measures in."""
        raise NotImplementedError

    def click(self, x, y, button=1, hold=0.05):
        raise NotImplementedError

    def copy(self, text):
        raise NotImplementedError

    def programs(self):
        """The process numbers of the app itself, without its children."""
        raise NotImplementedError

    def close(self):
        pass

    def focus_record(self, why):
        """Keeps where the focus went, on a platform that can tell."""

    # Seeing.
    def words(self):
        """The text in the picture. Only the app itself is read: what lies around it spoils the reading of pale text."""
        return eyes.words(self.picture(), self.app_box())

    def app_box(self):
        return None

    def seen(self):
        return self.words() if self.by_picture else self.elements()

    def matches(self, name=None, role=None, exact=False, seen=None):
        want = tidy(name).lower() if name else None
        found = []
        for item in self.seen() if seen is None else seen:
            texts = [tidy(item["name"]).lower(), tidy(item.get("value")).lower()]
            if role and not self.by_picture and item["role"] != role:
                continue
            if want is None or any(t == want if exact else want in t for t in texts):
                first = (item["name"] or "").split("\n")[0]
                found.append(((tidy(item["name"]) != tidy(name), tidy(first) != tidy(name), tidy(first.split(",")[0]) != tidy(name), want not in texts, item["w"] * item["h"]), item))
        return [item for _, item in sorted(found, key=lambda pair: pair[0])]

    def locate(self, name=None, role=None, exact=False, nth=0, timeout=10, by="both"):
        """In the screen reader tree first. What does not turn up there within 2 s is also looked for in the picture, unless `by` says tree;
        `by` picture looks nowhere else. The answer tells which of the two it was."""
        begin = time.monotonic()
        for _ in looks(timeout):
            found = self.matches(name, role, exact) if by != "picture" else []
            if len(found) > nth:
                return found[nth]
            if name and not self.by_picture and (by == "picture" or by == "both" and time.monotonic() > begin + min(self.picture_after, timeout)):
                words = self.words()
                found = self.matches(name, None, exact, words) or eyes.lookalikes(name, words, exact)
                if len(found) > nth:
                    return {**found[nth], "by": "picture"}
            time.sleep(0.2)
        blind = f"; pictures cannot be read: {eyes.trouble[0]}" if eyes.trouble and by != "tree" else ""
        raise NotSeen(f"{role or 'anything'} named {name!r} not seen in {timeout} s{blind}")

    def do_eyes(self, picture):
        self.by_picture = picture

    def do_handed(self):
        """What the app gave the loudspeaker, where the recording cannot hold it. None: the recording is the proof."""
        return None

    def do_see(self):
        return self.seen()

    def screen(self):
        """Width, height and pixels per point of what elements() measures in."""
        raise NotImplementedError

    def do_view(self):
        """The whole screen reader tree with the nameless parts too, in the order it is read: role, name, place, depth, states and the platform's raw facts."""
        return {"screen": self.screen(), "items": self.elements(every=True)}

    def do_find(self, **what):
        # A long wait says whether the looking was slow (the machine) or the thing came late (the app).
        took, read, begin = [], [], time.monotonic()

        def timed(real, times):
            def call(*given, **named):
                at = time.monotonic()
                try:
                    return real(*given, **named)
                finally:
                    times.append(time.monotonic() - at)
            return call

        self.matches, self.words = timed(self.matches, took), timed(self.words, read)
        try:
            item = self.locate(**what)
        finally:
            del self.matches, self.words
        waited = time.monotonic() - begin
        return {**item, "waited_s": round(waited, 1), "looks": len(took), "longest_look_s": round(max(took, default=0), 1),
                "picture_reads_s": [round(s, 1) for s in read]} if waited > 5 else item

    def do_find_any(self, names, timeout=10):
        """The first of several things to turn up."""
        for _ in looks(timeout):
            seen = self.seen()
            for name in names:
                if self.matches(name, seen=seen):
                    return name
            time.sleep(0.2)
        raise NotSeen(f"none of {names} seen in {timeout} s")

    def do_gone(self, name, role=None, exact=False, timeout=10):
        for _ in looks(timeout):
            if not self.matches(name, role, exact):
                return
            time.sleep(0.2)
        raise NotSeen(f"{name!r} is still there after {timeout} s")

    def do_shot(self, path, width=None, quality=60):
        image = self.picture()
        if width and image.width > width:
            image = image.resize((width, image.height * width // image.width))
        image.convert("RGB").save(path, quality=quality)
        return [image.width, image.height]

    def do_watch(self, who, seconds=5, mirror=False):
        """Looks at friend number `who`'s picture again and again: when, what clock it showed, how old that was, and `dark` when the place where it was has gone black.
        `mirror` for one's own camera, which people are shown the wrong way round."""
        looks, end = [], time.monotonic() + seconds
        while time.monotonic() < end:
            before = time.time()
            image = ImageOps.mirror(self.picture()) if mirror else self.picture()
            now = (before + time.time()) / 2
            seen = next((p for p in pattern.read(image) if p["who"] == who), None)
            if seen:
                self.places[who] = seen
            looks.append({"t": round(now, 2), "clock": seen and seen["clock"], "age": seen and round(pattern.age(seen["clock"], now), 2),
                          "dark": not seen and who in self.places and pattern.dark(image, self.places[who])})
        return looks

    def do_codes(self):
        """Every pattern on the screen, moving or in a picture somebody sent: number and value."""
        return [[p["who"], p["clock"]] for p in pattern.read(self.picture())]

    def do_draw(self, path, code):
        """A picture nobody else has: a pattern of its own (number 3, `code` up to 16383) that can be read again on any screen."""
        import random
        from PIL import Image, ImageDraw
        pick = random.Random(code)
        image = Image.new("RGB", (640, 400), tuple(pick.randrange(60, 200) for _ in range(3)))
        draw = ImageDraw.Draw(image)
        for _ in range(12):
            x, y, r = pick.randrange(640), pick.randrange(180), pick.randrange(10, 50)
            draw.ellipse((x - r, y - r, x + r, y + r), fill=tuple(pick.randrange(256) for _ in range(3)))
        pattern.paint(draw, 32, 220, 36, 3, code)
        image.save(path)

    def do_read(self):
        """The words a person would read in the picture on the screen, whatever the tree says."""
        return [w["name"] for w in self.words()]

    def do_cost(self):
        """Processor seconds so far and memory in use, of the app with its children, and how busy the whole machine is."""
        seconds = memory = 0
        for number in self.programs():
            try:
                parent = psutil.Process(number)
                for one in [parent, *parent.children(recursive=True)]:
                    used = one.cpu_times()
                    seconds, memory = seconds + used.user + used.system, memory + one.memory_info().rss
            except (psutil.NoSuchProcess, psutil.AccessDenied):
                continue
        whole = psutil.cpu_times()
        return {"cpu_s": round(seconds, 2), "memory_mb": round(memory / 1e6), "idle_s": whole.idle, "cores": psutil.cpu_count()}

    # Doing.
    def settled(self, still=0.25, **what):
        """Waits until the thing has stopped moving: nobody taps a button in the instant it slides in."""
        item, since, end = self.locate(**what), time.monotonic(), time.monotonic() + 10
        while time.monotonic() - since < still:
            time.sleep(0.08)
            again = self.locate(**what)
            if any(abs(again[k] - item[k]) > 1 for k in "xywh"):
                since = time.monotonic()
                if since > end:
                    raise NotSeen(f"{what} does not stop moving")
            item = again
        return item

    def do_tap(self, button=1, hold=0.05, still=0.25, beside=None, **what):
        """`beside` taps that far right of and below the left upper corner of the thing instead of its middle."""
        item = self.settled(0 if self.by_picture else still, **what)
        x, y = item["x"] + item["w"] / 2, item["y"] + item["h"] / 2
        if beside:
            x, y = item["x"] + beside[0], item["y"] + beside[1]
        told = self.click(x, y, button, hold) or {}
        return {**told, "by": item.get("by", "tree"), "name": item["name"], "role": item["role"], "x": x, "y": y}

    def do_tap_at(self, x, y, button=1, hold=0.05):
        self.click(x, y, button, hold)

    def do_fill(self, text, secret=False, delay=0.02, **what):
        """As a person does it: tap the field, wait for the cursor (and tap once more if none comes, told as `taps`), type, look at what stands there."""
        spot = {**self.do_tap(**what), "taps": 1}
        if self.by_picture:
            time.sleep(0.5)
        else:
            cursor = lambda: any(i["focused"] and i["role"] == "field" for i in self.elements())
            try:
                self._until(cursor, 3, "no cursor")
            except NotSeen:
                spot = {**self.do_tap(**what), "taps": 2}
                try:
                    self._until(cursor, 3, f"no cursor in {what} after two taps")
                except NotSeen as error:
                    self.focus_record("no-cursor")  # Before the letter that is typed to see where keys go.
                    raise NotSeen(f"{error}; {self._keys_go()}") from error
            self.focus_record("worked")
        time.sleep(0.1)
        self.do_type(text, delay)
        if not secret and not self.by_picture:
            want = tidy(text)
            self._until(lambda: any(i["focused"] and tidy(i["value"]).endswith(want) for i in self.elements()), 3, f"typed {text!r} but it does not stand in {what}")
        return spot

    def _keys_go(self):
        """Where the focus is and whether a letter still lands, for a field that took no cursor."""
        holder = next((i for i in self.elements(True) if i["focused"]), None)
        self.do_type("q")
        time.sleep(0.5)
        landed = any(i["role"] == "field" and i["value"].endswith("q") for i in self.elements())
        where = f"{holder['role'] or 'a nameless thing'} {holder['name'][:40]!r}, {holder['w']:.0f}x{holder['h']:.0f}" if holder else "nothing"
        return f"the focus is on {where}, and a typed letter {'lands in a field' if landed else 'lands in no field'}"

    def do_paste(self, text, **what):
        """Pastes text that was copied elsewhere."""
        self.do_tap(**what)
        time.sleep(0.4)
        self.copy(text)
        self.do_key("Control+v")

    def _until(self, check, seconds, complaint):
        for _ in looks(seconds):
            if check():
                return
            time.sleep(0.05)
        raise NotSeen(complaint)

    # Sound: what this friend says and hears.
    def do_say(self, path):
        """Speaks the sentence in the file; tells when it began."""
        raise NotImplementedError

    def do_record(self, folder):
        """From now on, keeps what the friend says (mouth.s16) and hears (ears.s16), both one channel at 16000 Hz."""
        raise NotImplementedError

    def do_record_stop(self):
        raise NotImplementedError


def run(*command, timeout=20, **more):
    return subprocess.run([str(c) for c in command], check=True, capture_output=True, timeout=timeout, **more).stdout
