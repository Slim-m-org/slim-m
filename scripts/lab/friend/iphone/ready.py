#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Gets a simulated iPhone ready on a Mac, before any friend uses it.

    ready.py boot <folder>            picks and boots an iPhone; its id goes to <folder>/iphone
    ready.py driver <folder>          starts the driver built into <folder>/driver and waits until it answers
    ready.py app <folder> <Runner.app>  installs the app, starts it once for nothing and waits until the Mac has caught its breath

A Mac that just booted a simulator is busy with it for minutes; friends started into that were too slow for their own time limits.
"""
import contextlib
import json
import os
import plistlib
import re
import subprocess
import sys
import time
from pathlib import Path

import psutil
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from driver import NotSeen  # noqa: E402
from iphone import APP, Finger, simctl  # noqa: E402

WANTED = os.environ.get("IPHONE_NAME", "iPhone 17")


# Words nobody typed: no corrections, no capitals, no lesson about sliding fingers over the keyboard, no offers to make up a password or to keep it.
TYPED = dict.fromkeys(("KeyboardAutocorrection", "KeyboardAutocapitalization", "KeyboardPrediction", "KeyboardShowPredictionBar", "KeyboardCheckSpelling", "SmartPunctuationEnabled"), False)
SETTINGS = {"com.apple.Preferences": TYPED, "com.apple.keyboard.preferences": {**TYPED, "DidShowContinuousPathIntroduction": True}, "com.apple.WebUI": {"AutoFillPasswords": False}}


def machine():
    memory = psutil.virtual_memory()
    return f"load {psutil.getloadavg()[0]:.0f} on {psutil.cpu_count()} cores, {memory.available >> 20} of {memory.total >> 20} MB free, {psutil.swap_memory().used >> 20} MB swapped"


def needed(*words, limit, tries=2):
    """What nothing goes on without is tried again."""
    for left in reversed(range(tries)):
        try:
            return simctl(*words, timeout=limit)
        except NotSeen as error:
            print(error, "- once more" if left else "- given up", f"({machine()})", flush=True)
            if not left:
                raise SystemExit(f"cannot go on without simctl {words[0]}") from None


def nice(*words, limit=20, tries=2):
    """What is only pleasant to have may fail. True when it worked."""
    for _ in range(tries):
        try:
            simctl(*words, timeout=limit)
            return True
        except NotSeen as error:
            print("not needed:", error, flush=True)
    return False


def pick(listed, wanted=WANTED):
    """The wanted model on the newest iOS there is, or else any iPhone: its name, id and iOS, and the folder of its data when it is not running."""
    found = []
    for runtime, devices in listed["devices"].items():
        version = re.search(r"iOS-(\d+)-(\d+)", runtime)
        found += [(device["name"] == wanted, int(version[1]), int(version[2]), device["name"], device["udid"], runtime, device.get("dataPath", "") if device.get("state") == "Shutdown" else "")
                  for device in devices if version and device["name"].startswith("iPhone") and device.get("isAvailable", True)]
    if not found:
        raise SystemExit("no iPhone simulator on this Mac")
    return max(found)[3:]


def settle(data):
    """The settings as files, before the phone starts: a phone that just started may take minutes for each one it is told."""
    folder = Path(data) / "Library/Preferences"
    folder.mkdir(parents=True, exist_ok=True)
    for name, wanted in SETTINGS.items():
        file = folder / f"{name}.plist"
        file.write_bytes(plistlib.dumps({**(plistlib.loads(file.read_bytes()) if file.exists() else {}), **wanted}, fmt=plistlib.FMT_BINARY))


# What a new phone does on its own for its first quarter hour, none of which the app or the test needs. It left 0 % of a 3 core Mac free.
NOISY = re.compile(r"com\.apple\.(healthd|healthappd|chronod|amsengagementd|cloudd|bird|icloudmailagent|intelligenceplatformd|intelligencetasksd|intelligenceflowd"
                   r"|siriinferenced|siriknowledged|assistantd|assistant_service|ScreenTimeAgent|newsd|weatherd"
                   # Search, looking through photos, shortcuts, and keeping a watch, a calendar and accounts in step.
                   r"|searchd|corespotlightd|spotlightknowledged|photoanalysisd|mediaanalysisd|BackgroundShortcutRunner|mobileassetd|triald|suggestd|duetexpertd"
                   r"|companionappd|NPKCompanionAgent|bulletindistributord|addressbooksyncd|dataaccessd|remindd|SafariBookmarksSyncAgent)$")


def noisy(listing):
    """The services of `launchctl list` (process, status, name) that may be sent away."""
    return sorted({words[-1] for line in listing.splitlines() if (words := line.split()) and NOISY.match(words[-1])})


def hush(device, patience=120):
    """Best effort: a service that will not go stays, and the story goes on."""
    begin, gone = time.time(), []
    try:
        names = noisy(simctl("spawn", device, "launchctl", "list", timeout=60))
    except NotSeen as error:
        print("not needed:", error, flush=True)
        return
    for name in names:
        if time.time() - begin > patience:
            break
        if nice("spawn", device, "launchctl", "bootout", f"system/{name}", tries=1):
            gone.append(name)
    print(f"sent away {len(gone)} of {len(names)} background services: {', '.join(gone)}", flush=True)


def first_photo(device, folder):
    """The first picture a new phone is given starts its whole photo library, which took longer than a step may."""
    picture = folder / "first-photo.png"
    Image.new("RGB", (64, 64), "grey").save(picture)
    begin = time.time()
    if nice("addmedia", device, picture, limit=300, tries=1):
        print(f"the photo library is there after {time.time() - begin:.0f} s", flush=True)


def answers(device, quick=5, patience=300):
    """`bootstatus` is content long before the phone is at rest. Waits until a small program inside it is done quickly, twice in a row; gives what that one read, None when it never was."""
    begin, good, told = time.time(), 0, None
    while time.time() - begin < patience:
        asked = time.time()
        try:
            told = simctl("spawn", device, "defaults", "read", "com.apple.Preferences", "KeyboardAutocorrection", timeout=30)
        except NotSeen as error:  # A quick no is an answer, too.
            told = str(error)
        took = time.time() - asked
        good = good + 1 if took < quick else 0
        print(f"{time.time() - begin:4.0f} s  the phone answers after {took:.1f} s: {told[-80:]}; {machine()}", flush=True)
        if good == 2:
            return told
        time.sleep(2)
    print("the phone never answered quickly, going on all the same", flush=True)
    return None


def start(device):
    for _ in range(2):
        begin = time.time()
        nice("boot", device, limit=180, tries=1)  # It may be up already, and bootstatus starts it if it is not.
        try:
            simctl("bootstatus", device, "-b", timeout=420)
            print(f"booted in {time.time() - begin:.0f} s; {machine()}", flush=True)
            return
        except NotSeen as error:
            print(error, flush=True)
            nice("shutdown", device, limit=60, tries=1)
    raise SystemExit("the phone did not start")


def boot(folder):
    print(machine(), flush=True)
    name, device, runtime, data = pick(json.loads(needed("list", "devices", "available", "-j", limit=180)))
    print("phone", name, runtime, flush=True)
    (folder / "iphone").write_text(device)
    if data:
        try:
            settle(data)
        except (OSError, ValueError) as error:
            print("not needed: settings before the start:", error, flush=True)
    start(device)
    kept = answers(device)
    if kept is not None and kept != "0":
        print("the settings did not last through the start, telling the phone", flush=True)
        for domain, wanted in SETTINGS.items():
            if not all(nice("spawn", device, "defaults", "write", domain, key, "-bool", "YES" if value else "NO") for key, value in wanted.items()):
                break  # A phone that does not take one will hardly take the next.
    # A person's status bar, the same in every picture.
    nice("status_bar", device, "override", "--time", "9:41", "--batteryState", "charged", "--batteryLevel", "100")


def quieten(plan):
    """No film and no pictures of the test's own: they cost what the calls need."""
    if isinstance(plan, dict):
        if "TestBundlePath" in plan:
            plan.update(SystemAttachmentLifetime="keepNever", UserAttachmentLifetime="keepNever", PreferredScreenCaptureFormat="screenshots", TestTimeoutsEnabled=False)
        for part in plan.values():
            quieten(part)
    elif isinstance(plan, list):
        for part in plan:
            quieten(part)
    return plan


def driver(folder, tries=2, patience=300):
    device, finger = (folder / "iphone").read_text().strip(), Finger()
    if finger.there():
        return
    plan = next((folder / "driver").rglob("*.xctestrun"), None)
    if not plan:
        raise SystemExit("the driver was not built")
    plan.write_bytes(plistlib.dumps(quieten(plistlib.loads(plan.read_bytes()))))
    for number in range(tries):
        log, begin = folder / f"driver-{int(time.time())}.log", time.time()
        with log.open("wb") as out:
            process = subprocess.Popen(["xcodebuild", "test-without-building", "-xctestrun", str(plan), "-destination", f"id={device}", "-parallel-testing-enabled", "NO",
                                        "-resultBundlePath", str(log.with_suffix(".xcresult"))], stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT, start_new_session=True,
                                       env={**os.environ, "TEST_RUNNER_DRIVER_PORT": str(finger.port), "NSUnbufferedIO": "YES"})
        while process.poll() is None and time.time() - begin < patience:
            if finger.there():
                print(f"the driver answers after {time.time() - begin:.0f} s", flush=True)
                return
            time.sleep(2)
        if process.poll() is None:
            process.terminate()
            with contextlib.suppress(subprocess.TimeoutExpired):
                process.wait(30)
        print(f"try {number + 1}: no driver after {time.time() - begin:.0f} s; {machine()}\n" + log.read_text(errors="replace")[-3000:], flush=True)
        if number + 1 < tries:
            nice("shutdown", device, limit=60, tries=1)
            start(device)
            answers(device, patience=120)
    raise SystemExit("the driver did not start")


def busy():
    """How much of the processor is free, and who has the rest."""
    told = subprocess.run(["top", "-l", "2", "-s", "4", "-n", "6", "-o", "cpu", "-stats", "command,cpu"], capture_output=True, text=True, timeout=60).stdout
    last = told[told.rindex("CPU usage"):]
    return float(re.search(r"([\d.]+)% idle", last)[1]), re.findall(r"^(\S.*?)\s+([\d.]+)\s*$", last[last.index("COMMAND"):], re.M)


def calm(free=45, looks=3, patience=600):
    """Waits until the processor was mostly free several times in a row. False when it never was."""
    begin, good = time.time(), 0
    while good < looks:
        try:
            idle, who = busy()
        except (subprocess.SubprocessError, ValueError, TypeError) as error:
            print("not needed: top:", error, flush=True)
            return False
        good = good + 1 if idle >= free else 0
        print(f"{time.time() - begin:4.0f} s  {idle:3.0f} % free ", ", ".join(f"{name} {share}" for name, share in who[:5]), flush=True)
        if time.time() - begin > patience:
            return False
    return True


def app(folder, bundle):
    device = (folder / "iphone").read_text().strip()
    begin = time.time()
    needed("install", device, bundle, limit=300)
    print(f"installed in {time.time() - begin:.0f} s", flush=True)
    begin = time.time()
    nice("launch", device, APP, limit=240, tries=1)  # Only to have the first, slow start behind us.
    finger = Finger()
    while time.time() - begin < 240:
        with contextlib.suppress(Exception):
            tree = finger.ask("tree", app=APP)
            if any(item["label"] and item["type"] not in (2, 4) for item in tree):
                print(f"first page after {time.time() - begin:.0f} s, {len(tree)} things in the tree", flush=True)
                break
        time.sleep(2)
    nice("terminate", device, APP, tries=1)  # It may have ended by itself.
    first_photo(device, folder)
    hush(device)
    print("calm" if calm() else "still busy, going on all the same", flush=True)


if __name__ == "__main__":
    here = Path(sys.argv[2]).resolve()
    {"boot": boot, "driver": driver, "app": app}[sys.argv[1]](here, *sys.argv[3:])
