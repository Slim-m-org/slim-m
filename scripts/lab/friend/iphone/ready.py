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

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from driver import NotSeen  # noqa: E402
from iphone import APP, Finger, simctl  # noqa: E402

WANTED = os.environ.get("IPHONE_NAME", "iPhone 17")


def pick(listed, wanted=WANTED):
    """The wanted model on the newest iOS there is, or else any iPhone."""
    found = []
    for runtime, devices in listed["devices"].items():
        version = re.search(r"iOS-(\d+)-(\d+)", runtime)
        found += [(device["name"] == wanted, int(version[1]), int(version[2]), device["name"], device["udid"], runtime) for device in devices
                  if version and device["name"].startswith("iPhone") and device.get("isAvailable", True)]
    if not found:
        raise SystemExit("no iPhone simulator on this Mac")
    return max(found)[3:]


def boot(folder):
    name, device, runtime = pick(json.loads(simctl("list", "devices", "available", "-j")))
    print("phone", name, runtime, flush=True)
    (folder / "iphone").write_text(device)
    begin = time.time()
    with contextlib.suppress(NotSeen):  # It may be up already.
        simctl("boot", device, timeout=300)
    simctl("bootstatus", device, "-b", timeout=900)
    print(f"booted in {time.time() - begin:.0f} s", flush=True)
    # Words nobody typed: no corrections, no capitals, no lesson about sliding fingers over the keyboard.
    for name in ("KeyboardAutocorrection", "KeyboardAutocapitalization", "KeyboardPrediction", "KeyboardShowPredictionBar", "KeyboardCheckSpelling", "SmartPunctuationEnabled"):
        simctl("spawn", device, "defaults", "write", "com.apple.Preferences", name, "-bool", "NO")
        simctl("spawn", device, "defaults", "write", "com.apple.keyboard.preferences", name, "-bool", "NO")
    simctl("spawn", device, "defaults", "write", "com.apple.keyboard.preferences", "DidShowContinuousPathIntroduction", "-bool", "YES")
    # No offers to make up a password or to keep it: they lie over the fields while one types.
    simctl("spawn", device, "defaults", "write", "com.apple.WebUI", "AutoFillPasswords", "-bool", "NO")
    # A person's status bar, the same in every picture.
    simctl("status_bar", device, "override", "--time", "9:41", "--batteryState", "charged", "--batteryLevel", "100")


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


def driver(folder, tries=2, patience=600):
    device, finger = (folder / "iphone").read_text().strip(), Finger()
    if finger.there():
        return
    plan = next((folder / "driver").rglob("*.xctestrun"))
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
        print(f"try {number + 1}: no driver after {time.time() - begin:.0f} s\n" + log.read_text(errors="replace")[-3000:], flush=True)
    raise SystemExit("the driver did not start")


def busy():
    """How much of the processor is free, and who has the rest."""
    told = subprocess.run(["top", "-l", "2", "-s", "4", "-n", "6", "-o", "cpu", "-stats", "command,cpu"], capture_output=True, text=True, timeout=60).stdout
    last = told[told.rindex("CPU usage"):]
    return float(re.search(r"([\d.]+)% idle", last)[1]), re.findall(r"^(\S.*?)\s+([\d.]+)\s*$", last[last.index("COMMAND"):], re.M)


def calm(free=45, looks=3, patience=420):
    """Waits until the processor was mostly free several times in a row. False when it never was."""
    begin, good = time.time(), 0
    while good < looks:
        idle, who = busy()
        good = good + 1 if idle >= free else 0
        print(f"{time.time() - begin:4.0f} s  {idle:3.0f} % free ", ", ".join(f"{name} {share}" for name, share in who[:5]), flush=True)
        if time.time() - begin > patience:
            return False
    return True


def app(folder, bundle):
    device = (folder / "iphone").read_text().strip()
    begin = time.time()
    simctl("install", device, bundle, timeout=900)
    print(f"installed in {time.time() - begin:.0f} s", flush=True)
    begin = time.time()
    simctl("launch", device, APP, timeout=600)
    finger = Finger()
    while time.time() - begin < 300:
        with contextlib.suppress(Exception):
            tree = finger.ask("tree", app=APP)
            if any(item["label"] and item["type"] not in (2, 4) for item in tree):
                print(f"first page after {time.time() - begin:.0f} s, {len(tree)} things in the tree", flush=True)
                break
        time.sleep(2)
    with contextlib.suppress(NotSeen):  # It may have ended by itself.
        simctl("terminate", device, APP)
    print("calm" if calm() else "still busy, going on all the same", flush=True)


if __name__ == "__main__":
    here = Path(sys.argv[2]).resolve()
    {"boot": boot, "driver": driver, "app": app}[sys.argv[1]](here, *sys.argv[3:])
