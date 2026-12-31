#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The same key and menu sequences in TextEdit, in a bare Flutter field and in our app, to tell whose fault a lost selection or paste is.

    mac_keys.py OUR.app BARE.app OUT

Each key sequence runs twice: `real` sends a held key as a keyboard does, `plain` without the bits that say which side's key it is.
"""
import json
import os
import signal
import subprocess
import sys
import time
import traceback
from pathlib import Path

HELPERS = Path(__file__).resolve().parent / "friend"
sys.path.insert(0, str(HELPERS))
import eyes  # noqa: E402
from mac_input import Hand, combination  # noqa: E402

START, TYPED, CLIP = "old.words", "new.text", "pasted.example"
ALL, PASTE = ("key", "Control+a"), ("key", "Control+v")
TYPE = ("type", TYPED)
# name, what stands in the field before, what is done, what must stand there after
KEYS = [("Cmd+A, type", START, [ALL, TYPE], TYPED),
        ("Cmd+A, Backspace", START, [ALL, ("key", "Backspace")], ""),
        ("Cmd+V over all", START, [ALL, PASTE], CLIP),
        ("Cmd+V into empty", "", [PASTE], CLIP)]
MENU = [("menu Select All, type", START, [("menu", "Select All"), TYPE], TYPED),
        ("menu Select All, Paste", START, [("menu", "Select All"), ("menu", "Paste")], CLIP),
        ("menu Paste into empty", "", [("menu", "Paste")], CLIP)]
GAPS = (0, 1)
VARIANTS = ("real", "plain")
PAUSE = 1.2  # Longer than any double click time, so that no two clicks count as one.
ERASE = 30


def steps():
    """(row, variant, gap, before, actions, after). The menu has no held keys, so it runs once."""
    for variant in VARIANTS:
        for gap in GAPS:
            for name, before, actions, after in KEYS:
                yield f"{name} ({gap} s)", variant, gap, before, actions, after
    for name, before, actions, after in MENU:
        yield name, "real", 1, before, actions, after


def verdict(want, copied, seen):
    """By the copy, which asks the program, and by the picture, which asks nobody; both must agree."""
    by_copy = copied.strip().lower() == want.lower()
    by_picture = eyes.alike(want, seen, 0.9) if want else not any("old" in eyes.fold(one) for one in seen)
    if by_copy and by_picture:
        return "ok"
    picture = " ".join(dict.fromkeys(seen))[:30]
    return f"{'?' if by_copy or by_picture else 'FAIL'} copy {copied[:30]!r} pic {picture!r}"


def table(results, programs):
    """One line per sequence, one column per program and way of holding keys."""
    columns = [(p, v) for p in programs for v in VARIANTS]
    rows = list(dict.fromkeys(r["row"] for r in results))
    cells = {(r["row"], r["program"], r["variant"]): r["result"] for r in results}
    lines = ["| sequence | " + " | ".join(f"{p} {v}" for p, v in columns) + " |", "|---" * (len(columns) + 1) + "|"]
    return "\n".join(lines + ["| " + " | ".join([row, *(cells.get((row, *c), "-") for c in columns)]) + " |" for row in rows])


def chosen(api, pid, title):
    """Opens the Edit menu and picks from it, as the screen reader's user does. Tells what stood in the way, if anything did."""
    def child(element, wanted):
        return next((c for c in api.get(element, "AXChildren") or [] if api.get(c, "AXTitle") == wanted), None)

    edit = child(api.get(api.app(pid), "AXMenuBar"), "Edit")
    if edit is None:
        return "no Edit menu"
    api.press(edit)
    time.sleep(0.4)
    item = next((found for menu in api.get(edit, "AXChildren") or [] if (found := child(menu, title)) is not None), None)
    if item is None or api.get(item, "AXEnabled") is False:
        api.key(53, True)
        api.key(53, False)
        return f"{title} {'is missing' if item is None else 'is greyed out'}"
    error = api.press(item)
    return f"press error {error}" if error else ""


class Program:
    """One of the three, with the one field that is worked on."""

    def __init__(self, name, path, driver, api, file=None):
        self.name, self.path, self.driver, self.api, self.file = name, Path(path), driver, api, file
        self.pid = self.spot = self.blank = self.click = None

    def _pid(self):
        import psutil
        within = str(self.path / "Contents")
        return next((p.pid for p in psutil.process_iter(["exe"]) if (p.info["exe"] or "").startswith(within)), None)

    def _window(self):
        return next((w for w in self.api.windows() if w["pid"] == self.pid and w["layer"] == 0 and w["w"] >= 300 and w["h"] >= 300), None)

    def _wait(self):
        end = time.monotonic() + 60
        while True:
            self.pid = self._pid()
            if self.pid and self._window():
                break
            if time.monotonic() > end:
                raise RuntimeError(f"{self.name} shows no window")
            time.sleep(0.3)
        time.sleep(3)

    def open(self):
        self.close()
        if self.file:
            self.file.write_text("")
        subprocess.run(["open", "-F", "-a", self.path, *([self.file] if self.file else [])], check=True)
        self._wait()
        main = next(iter(self.api.get(self.api.app(self.pid), "AXWindows") or []), None)
        if main is not None:
            self.api.put(main, "AXPosition", (40, 40))
            self.api.put(main, "AXSize", (900, 600))
            time.sleep(1.5)
        w = self._window()
        if self.file:
            self.spot = {"x": w["x"] + 2, "y": w["y"] + 28, "w": w["w"] - 4, "h": 220}
            self.click, self.blank = (w["x"] + w["w"] - 20, w["y"] + 230), (w["x"] + w["w"] / 2, w["y"] + 12)
        else:
            self._field(w["x"] + w["w"] / 2, w["y"] + 28 + (w["h"] - 28) / 2, 400, 56)

    def _field(self, cx, cy, wide, high):
        self.spot = {"x": cx - wide / 2, "y": cy - high / 2, "w": wide, "h": high}
        self.click, self.blank = (cx + wide / 2 - 8, cy), (cx, cy - high / 2 - 40)

    def front(self):
        self.driver.pid = self.pid  # The system's questions are every window that is not this one's.
        if next((w["pid"] for w in self.api.windows() if w["layer"] == 0), None) != self.pid:
            subprocess.run(["open", "-a", self.path], check=True)
            time.sleep(1)

    def close(self):
        if pid := self._pid():
            os.kill(pid, signal.SIGKILL)
            time.sleep(1)


class Ours(Program):
    def open(self):
        self.close()
        self.driver.do_start(width=1200, height=700)
        self.pid = self.driver.pid
        time.sleep(3)
        self.driver.do_tap(name="Connect to a Space", timeout=40)
        time.sleep(2)
        found = self.driver.do_find(name="chat.example", role="field")
        self._field(found["x"] + found["w"] / 2, found["y"] + found["h"] / 2, found["w"], found["h"])


class Bench:
    def __init__(self, api, driver, out):
        self.api, self.driver, self.hand, self.out = api, driver, Hand(api), out
        self.real = dict(api.FLAGS)

    def held(self, variant):
        self.api.FLAGS.update(self.real if variant == "real" else {name: flag & ~0xFFFF for name, flag in self.real.items()})

    def press(self, combo):
        held, code = combination(combo)
        self.hand.press(code, held)

    def read(self, program):
        picture = self.driver.picture()
        s = program.spot
        box = (round(s["x"]), round(s["y"]), round(s["x"] + s["w"]), round(s["y"] + s["h"]))
        return picture, [w["name"] for w in eyes.words(picture, box, 3)]

    def copied(self):
        self.held("real")
        self.driver.copy("")
        self.press("Control+a")
        time.sleep(0.4)
        self.press("Control+c")
        time.sleep(0.6)
        return self.driver.do_clipboard()

    def reset(self, program, before):
        """A fresh cursor at the end by one click, then only keys that hold nothing, which work either way."""
        program.front()
        self.hand.click(*program.blank)
        time.sleep(PAUSE)
        self.hand.click(*program.click)
        time.sleep(PAUSE)
        for _ in range(ERASE):
            self.press("Backspace")
            time.sleep(0.02)
        self.hand.type(before, 0.05)
        self.press("ArrowRight")
        time.sleep(0.8)
        seen = self.read(program)[1]
        return eyes.alike(before, seen) if before else not any("old" in eyes.fold(one) or "pasted" in eyes.fold(one) for one in seen)

    def windows(self):
        return {(w["owner"], w["pid"]): w for w in self.api.windows() if w["layer"] < 100 and w["w"] > 100 and w["h"] > 50}

    def step(self, program, variant, gap, before, actions, after):
        self.held(variant)
        self.driver.copy(CLIP)
        if not self.reset(program, before):
            program.open()
            self.driver.copy(CLIP)
            if not self.reset(program, before):
                return {"result": f"no start: the field does not read {before!r}"}
        known, told = set(self.windows()), []
        for n, (kind, what) in enumerate(actions):
            if n:
                time.sleep(gap)
            if kind == "key":
                self.press(what)
            elif kind == "type":
                self.hand.type(what, 0.05)
            elif trouble := chosen(self.api, program.pid, what):
                told.append(trouble)
        time.sleep(2)
        asked = [f"{owner} {round(w['w'])}x{round(w['h'])}" for (owner, pid), w in self.windows().items() if (owner, pid) not in known]
        picture, seen = self.read(program)
        if asked:
            picture.save(self.out / f"asked-{program.name}-{time.monotonic_ns()}.webp")
            self.driver.questions.answer()
            time.sleep(1)
        copied = self.copied()
        result = verdict(after, copied, seen)
        result += "".join(f"; {one}" for one in told) + (f"; ASKED {', '.join(asked)}" if asked else "")
        return {"result": result, "copied": copied, "read": seen, "asked": asked, "picture": picture}


def main(ours, bare, out):
    os.environ["LAB_APP"] = str(ours)
    import mac_api
    import macos
    out.mkdir(parents=True, exist_ok=True)
    for key in ("NSAutomaticCapitalizationEnabled", "NSAutomaticSpellingCorrectionEnabled", "NSAutomaticPeriodSubstitutionEnabled"):
        subprocess.run(["defaults", "write", "-g", key, "-bool", "false"], check=True)
    driver = macos.Driver()
    bench, results = Bench(mac_api, driver, out), []
    programs = [Program("textedit", "/System/Applications/TextEdit.app", driver, mac_api, out / "field.txt"),
                Program("bare", bare, driver, mac_api), Ours("ours", ours, driver, mac_api)]
    for program in programs:
        try:
            program.open()
        except Exception:
            print(f"{program.name} did not open: {traceback.format_exc()[-900:]}", flush=True)
            continue
        for row, variant, gap, before, actions, after in steps():
            try:
                done = bench.step(program, variant, gap, before, actions, after)
            except Exception as error:  # One broken step must not take the table with it.
                done = {"result": f"broke: {type(error).__name__}: {error}"[:120]}
            picture = done.pop("picture", None)
            if picture and done["result"] != "ok":
                picture.crop((0, 0, 1280, 800)).save(out / f"{program.name}-{variant}-{len(results)}.webp")
            results.append({"program": program.name, "row": row, "variant": variant, **done})
            print(f"{program.name} {variant} | {row} | {done['result']}", flush=True)
            (out / "keys.json").write_text(json.dumps(results, indent=1, ensure_ascii=False))
        program.close()
    told = table(results, [p.name for p in programs])
    (out / "keys.md").write_text(told + "\n")
    print(f"\n{told}\n\nquestions of the system: {json.dumps(driver.questions.told, ensure_ascii=False)}", flush=True)
    driver.close()
    return 0 if results else 1


if __name__ == "__main__":
    sys.exit(main(*(Path(p).resolve() for p in sys.argv[1:4])))
