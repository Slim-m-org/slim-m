# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The windows in which macOS asks for permission. They belong to other programs and stand in front of the app, so they are answered as they come, as a person does."""
import time

import eyes
import mac_tree
from driver import tidy

ASKERS = {"UserNotificationCenter", "CoreServicesUIAgent", "SecurityAgent", "universalAccessAuthWarn", "Problem Reporter", "UserNoticeCenter"}
QUIET = {"Window Server", "Dock", "Finder", "Control Center", "SystemUIServer", "Spotlight", "Google Chrome", "Python", "python3.13"}  # Never ask; any other program is only told yes.
YES = ("Allow", "Always Allow", "OK", "Continue")
NO = ("Don’t Allow", "Don't Allow", "Deny", "Ignore", "Not Now", "Later", "Cancel", "Close")
AGAIN_S = 4


class Questions:
    def __init__(self, api, driver):
        self.api, self.driver = api, driver
        self.told, self.tried, self.known = [], {}, set()

    def answer(self):
        """Presses yes where there is one; a window that can only be closed is closed when it comes from ASKERS. Gives nothing back, so that a wait goes on."""
        for window in self.api.windows():
            spot = tuple(round(window[k]) for k in ("pid", "x", "y", "w", "h"))
            if window["pid"] != self.driver.pid and window["owner"] not in QUIET and window["w"] > 100 and window["h"] > 50 and time.monotonic() > self.tried.get(spot, 0):
                self.tried[spot] = time.monotonic() + AGAIN_S
                self._one(window)

    def _one(self, window):
        box = (window["x"], window["y"], window["x"] + window["w"], window["y"] + window["h"])
        app = self.api.app(window["pid"])
        seen, by = mac_tree.inside(mac_tree.walk(self.api.get(app, "AXWindows") or [], self.api.attributes, lambda _: False), box), "tree"
        if not any(i["role"] == "button" for i in seen):
            seen, by = eyes.words(self.driver.picture(), tuple(round(v) for v in box)), "picture"
        wanted = YES + NO if window["owner"] in ASKERS else YES
        button = next((i for label in wanted for i in seen if tidy(i["name"]) == label and i["role"] in ("button", "text")), None)
        words = " / ".join(dict.fromkeys(tidy(i["name"] or i["value"]) for i in seen if i["name"] or i["value"]))[:400]
        if button or words and (window["owner"], words) not in self.known:
            self.known.add((window["owner"], words))
            self.told.append({"t": round(time.time(), 1), "from": window["owner"], "asked": words, "answered": button and button["name"], "by": by})
        if button:
            self.driver.hand.click(button["x"] + button["w"] / 2, button["y"] + button["h"] / 2)
            time.sleep(0.7)
