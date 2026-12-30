# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What the Mac app's own window has to do, the same for the probe and the story. `ask` asks the helper at the app."""
import time

from .friend import FriendError

SPLASH = [360, 260]


def _within(seconds, check, complaint):
    end = time.monotonic() + seconds
    while not check():
        if time.monotonic() > end:
            raise FriendError(complaint)
        time.sleep(0.2)


def stays(ask):
    begin = time.monotonic()
    ask("start")
    while time.monotonic() < begin + 30:
        time.sleep(1)
    if not (ask("alive") and ask("shown")):
        raise FriendError(f"30 s after its start the app runs: {ask('alive')}, its window shows: {ask('shown')}")
    return {"runs and shows after s": 30}


def grows(ask):
    """A release build prints no log, so the app's view is measured instead of looking for its warning."""
    started = ask("start")
    line, (left, top, right, bottom) = started["windows since the start"], started["window"]
    sizes = [(at, [round(v) for v in window]) for at, windows in line for window in windows]
    splash = next((at for at, size in sizes if size == SPLASH), None)
    full = next((at for at, size in sizes if splash is not None and at > splash and size[0] > SPLASH[0]), None)
    if full is None:
        raise FriendError(f"the window did not go from {SPLASH} to full size: {line}")
    wide = right - left
    # Sign-in centres its buttons in the window or right of its side panel, so a centre left of the middle means a narrower app view.
    centres = [round(i["x"] + i["w"] / 2 - left) for i in ask("see") if i["name"].startswith("Connect to a Space")]
    if not centres or centres[0] < wide / 2 - 2:
        raise FriendError(f"the window is {wide} wide, but the button to connect is laid out around {centres}")
    return {"splash at s": splash, "full at s": full, "window": [wide, bottom - top]}


def _close(ask):
    ask("tap", name="close the window", role="button")


def close_hides(ask):
    ask("start")
    _close(ask)
    _within(5, lambda: not ask("shown"), "the red button left the window there")
    time.sleep(5)
    if not ask("alive"):
        raise FriendError("close to tray is on, but the red button ended the app")
    ask("foreground")
    if not ask("shown"):
        raise FriendError("open -a did not bring the hidden window back")
    return {"hidden": True, "process lives": True, "open -a brings it back": True}


def close_quits(ask):
    ask("start")
    ask("stop")
    ask("close_to_tray", on=False)
    ask("start", fresh=False)
    _close(ask)
    _within(10, lambda: not ask("alive"), "close to tray is off, but the app lives on after the red button")
    return {"red button quits": True}


def command_q(ask):
    ask("start")
    if not ask("alive"):
        raise FriendError("the app does not run")
    if (told := ask("stop")) != "ended":
        raise FriendError(f"Command and Q did not end the app: {told}")
    return {"Command and Q quits": True}


CHECKS = (
    ("the app still runs 30 s after its start", stays),
    ("the window grows from the start picture to full size", grows),
    ("close to tray on: red button hides, open -a brings back", close_hides),
    ("close to tray off: red button quits", close_quits),
    ("Command and Q quits", command_q),
)
