# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What the first-click tries need on the screen: a window of another program to make ours inactive, and small native windows to hold macOS itself against."""
import subprocess
import sys
import time
from pathlib import Path

import mac_api
from driver import NotSeen

OTHER = "Lab pattern"


def _of(pid):
    return next((w for w in mac_api.windows() if w["pid"] == pid and w["layer"] == 0), None)


def other_window(driver):
    """Below the app, so that it covers nothing that is clicked."""
    if not driver.pattern or driver.pattern.poll() is not None:
        here = Path(__file__).with_name("mac_window.py")
        driver.pattern = subprocess.Popen([sys.executable, here, str(driver.number), "20", str(driver.size[1] - 120)])
        driver._until(lambda: _of(driver.pattern.pid), 15, "no pattern window")


def _active(pid):
    return bool(mac_api.get(mac_api.app(pid), "AXFrontmost"))


def _middle(window):
    return window["x"] + window["w"] / 2, window["y"] + window["h"] / 2


def stage(driver, active, native):
    """Makes the window under test the active one or not, and leaves the pointer on the other window, so that every try starts from the same place."""
    pid = driver.native.pid if native else driver.pid
    other = _of(driver.pattern.pid)
    if not other:
        raise NotSeen("the other window is gone")
    where = _middle(other)
    if not active:
        driver.hand.click(*where)
    elif not _active(pid):
        if native:  # The title bar activates without reaching the view.
            window = _of(pid)
            driver.hand.click(window["x"] + window["w"] / 2, window["y"] + 10)
        else:
            driver.do_foreground()
    mac_api.pointer("move", *where)
    end = time.monotonic() + 3
    while _active(pid) != active and time.monotonic() < end:
        time.sleep(0.1)
    time.sleep(0.3)
    return _active(pid)


def open_native(driver, kind):
    """Tells the middle of the view that listens."""
    end_native(driver)
    driver.heard = driver.folder / f"native-{kind}.log"
    with driver.heard.open("w") as out:
        driver.native = subprocess.Popen([sys.executable, "-u", Path(__file__).with_name("mac_native.py"), kind], stdout=out)
    driver._until(lambda: _of(driver.native.pid), 15, f"no {kind} window")
    time.sleep(1)
    window = _of(driver.native.pid)
    return {"x": window["x"] + window["w"] / 2, "y": window["y"] + window["h"] - 60}


def heard(driver):
    return driver.heard.read_text().split()


def end_native(driver):
    if driver.native:
        driver.native.terminate()
        driver.native.wait(10)
        driver.native = None
