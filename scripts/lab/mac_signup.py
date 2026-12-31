#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Whether text can be typed into our sign-up page and into bare Flutter forms, with and without a screen reader at work.

    mac_signup.py BUILT FORM.app OUT

Each subject is first opened with the reader on, only to learn where things are. Then it is opened afresh twice, reader on and off, and played by those places alone.
"""
import json
import subprocess
import sys
import time
import traceback
from pathlib import Path

HELPERS = Path(__file__).resolve().parent / "friend"
sys.path.insert(0, str(HELPERS))
import eyes  # noqa: E402
import mac_fill  # noqa: E402

SUBJECTS = ("ours", "plain", "group", "obscured", "step")
READERS = ("on", "off")
FIRST = "first field: click, type"
# row, field it is about, how the cursor gets there, what is typed; password words grow, so that replaced dots still differ
STEPS = [("click Username, type", "username", "click", "maple"),
         ("click Password, type", "password", "click", "walnut"),
         ("away, click Username again, type", "username", "again", "cedar"),
         ("Tab to Password, type", "password", "Tab", "chestnutwood"),
         ("Shift+Tab to Username, type", "username", "Shift+Tab", "willow")]


def has(word, seen):
    return eyes.fold(word) in eyes.fold("".join(seen))


class Stage:
    """One app on the screen, played by the pointer and the keys."""

    def __init__(self, driver, api, out):
        self.driver, self.api, self.out = driver, api, out

    def open(self, app, reader, form=None):
        import macos
        self.driver.do_stop(hard=True)
        macos.forget()
        self.driver.path = app
        subprocess.run(["open", "-F", "-a", app, *(["--env", f"LAB_FORM={form}"] if form else [])], check=True)
        end = time.monotonic() + 60
        while not (pid := self._pid(app)) or not any(w["pid"] == pid and w["w"] >= 500 for w in self.api.windows()):
            if time.monotonic() > end:
                raise RuntimeError(f"{app.name} shows no window")
            time.sleep(0.3)
        self.driver.pid, self.driver.app = pid, self.api.app(pid)
        time.sleep(4)
        self.driver.questions.answer()
        self.driver._place(0, 25)
        if reader == "on":
            self.api.put(self.driver.app, "AXEnhancedUserInterface", True)
            time.sleep(2)

    def _pid(self, app):
        import psutil
        within = str(app / "Contents")
        return next((p.pid for p in psutil.process_iter(["exe"]) if (p.info["exe"] or "").startswith(within)), None)

    def click(self, spot, wait=0.8):
        self.driver.click(spot["x"] + spot["w"] / 2, spot["y"] + spot["h"] / 2)
        time.sleep(wait)

    def type(self, word):
        self.driver.do_type(word, 0.08)
        self.driver.do_key("ArrowRight")
        time.sleep(1.2)

    def look(self, spot):
        return self.driver.picture().crop(mac_fill.box(spot))

    def shot(self, name):
        self.driver.picture().crop((0, 0, 1280, 800)).save(self.out / f"{name}.webp")

    def arrived(self, spot, word, secret, before):
        """(typed text is there, what the witnesses said)."""
        if secret:
            return mac_fill.wrote(before, self.look(spot)), {}
        seen = [w["name"] for w in self.driver.field_words([spot])]
        held = self.driver.copied()
        return has(word, [held]) or has(word, seen), {"copied": held, "read": seen}

    def typed(self, spot, word, secret=False):
        """'ok', or 'NO' with whether a paste into the same cursor arrives, which needs no text input of the system."""
        before = self.look(spot)
        self.type(word)
        done, told = self.arrived(spot, word, secret, before)
        if done:
            return {"result": "ok", **told}
        pasted = f"pasted{word}"
        self.driver.do_key("Control+a")  # Replaces, so that a length limit never cuts the paste off.
        time.sleep(0.5)
        before = self.look(spot)
        self.driver.copy(pasted)
        self.driver.do_key("Control+v")
        time.sleep(1.2)
        done, after = self.arrived(spot, pasted, secret, before)
        return {"result": f"NO (paste {'ok' if done else 'no'})", **told, "after paste": after}

    # Where things are, learnt with the reader on.
    def _found(self, role, count=1, name=""):
        end = time.monotonic() + 30
        while True:
            found = sorted((i for i in self.driver.elements() if i["role"] == role and name in i["name"]), key=lambda i: (i["y"], i["x"]))
            if len(found) >= count:
                return [{k: i[k] for k in "xywh"} for i in found[:count]]
            if time.monotonic() > end:
                raise RuntimeError(f"not {count} {role} {name!r}: {[(i['role'], i['name']) for i in self.driver.elements()]}"[:400])
            time.sleep(0.3)

    def learn(self, subject, app, url):
        self.open(app, "on", None if subject == "ours" else subject)
        spots = {}
        if subject == "ours":
            spots["connect"] = self._found("button", name="Connect to a Space")[0]
            self.click(spots["connect"], 2)
            spots["first"] = self._found("field")[0]
            self.click(spots["first"])
            self.driver.copy(url)
            self.driver.do_key("Control+v")
            time.sleep(2)
        elif subject == "step":
            spots["first"] = self._found("field")[0]
        if "first" in spots:
            spots["continue"] = self._found("button", name="Continue")[0]
            self.click(spots["continue"], 4)
        spots["username"], spots["password"] = self._found("field", 2)
        self.shot(f"{subject}-learnt")
        return spots

    def play(self, subject, app, url, spots, reader):
        self.open(app, reader, None if subject == "ours" else subject)
        results, name = {}, f"{subject}-{reader}"
        if "connect" in spots:
            self.click(spots["connect"], 3)
        if "first" in spots:
            self.click(spots["first"])
            results[FIRST] = self.typed(spots["first"], "poplar")
            self.shot(f"{name}-0")
            if subject == "ours":
                self.driver.do_key("Control+a")
                self.driver.copy(url)
                self.driver.do_key("Control+v")
                time.sleep(1.5)
            self.click(spots["continue"], 4)
        away = {**spots["username"], "y": spots["username"]["y"] - 60}
        secret_field = subject in ("ours", "obscured")
        for number, (row, field, how, word) in enumerate(STEPS, 1):
            spot = spots[field]
            if how == "again":
                self.click(away)
            if how in ("click", "again"):
                self.click(spot)
            else:
                self.driver.do_key(how)
                time.sleep(0.8)
            results[row] = self.typed(spot, word, secret_field and field == "password")
            self.shot(f"{name}-{number}")
            print(f"{name} | {row} | {results[row]['result']}", flush=True)
        results["things in the tree at the end"] = {"result": str(len(self.driver.elements()))}
        return results


def table(results):
    """results: {(subject, reader): {row: {"result": ...}}}."""
    columns = [(s, r) for s in SUBJECTS for r in READERS if (s, r) in results]
    rows = [FIRST, *(step[0] for step in STEPS), "things in the tree at the end"]

    def cell(column, row):
        found = results[column]
        if row in found:
            return found[row]["result"]
        return "broke" if "broke" in found and row != FIRST else "-"

    lines = ["| step | " + " | ".join(f"{s} {r}" for s, r in columns) + " |", "|---" * (len(columns) + 1) + "|"]
    return "\n".join(lines + ["| " + " | ".join([row, *(cell(c, row) for c in columns)]) + " |" for row in rows])


def play_all(stage, apps, url, out):
    results = {}
    for subject in SUBJECTS:
        app = apps["ours" if subject == "ours" else "form"]
        try:
            spots = stage.learn(subject, app, url)
        except Exception:  # One subject that cannot be learnt must not take the table with it.
            print(f"{subject} could not be learnt: {traceback.format_exc()[-900:]}", flush=True)
            stage.shot(f"{subject}-lost")
            continue
        for reader in READERS:
            try:
                results[subject, reader] = stage.play(subject, app, url, spots, reader)
            except Exception as error:
                results[subject, reader] = {"broke": {"result": f"broke: {type(error).__name__}: {error}"[:80]}}
                print(f"{subject} {reader} broke: {traceback.format_exc()[-900:]}", flush=True)
            (out / "signup.json").write_text(json.dumps({f"{s} {r}": v for (s, r), v in results.items()}, indent=1, ensure_ascii=False))
            told = table(results)
            (out / "signup.md").write_text(told + "\n")
    return results


def main(built, form, out):
    import mac_api
    import macos
    from slimlab.native import Space
    out.mkdir(parents=True, exist_ok=True)
    for key in ("NSAutomaticCapitalizationEnabled", "NSAutomaticSpellingCorrectionEnabled", "NSAutomaticPeriodSubstitutionEnabled"):
        subprocess.run(["defaults", "write", "-g", key, "-bool", "false"], check=True)
    driver = macos.Driver()
    try:
        with Space(built, out.parent / "private-signup", "Lab") as space:
            results = play_all(Stage(driver, mac_api, out), {"ours": built / "slimm_app.app", "form": form}, space.way().url, out)
        print(f"\n{table(results)}\n\nquestions of the system: {json.dumps(driver.questions.told, ensure_ascii=False)}", flush=True)
    finally:
        driver.do_stop(hard=True)
        driver.close()
    return 0 if results else 1


if __name__ == "__main__":
    sys.exit(main(*(Path(p).resolve() for p in sys.argv[1:4])))
