# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What a founder is asked on the way in, answered as the app asks it."""
import sys
import types
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from slimlab import acts  # noqa: E402


class Founder:
    """A friend in a browser who sees one page after the other, and only what is on the page in front."""

    platform, name, phone = "web", "ann", False

    def __init__(self, *questions):
        self.way = types.SimpleNamespace(url="http://space")
        self.pages = [["Create account"], *questions, ["general"]]
        self.tapped = []

    def ask(self, what, **given):
        pass

    def fill(self, **given):
        pass

    def find_any(self, names, timeout=10):
        return next(n for n in names if any(shown.startswith(n) for shown in self.pages[0]))

    def find(self, name, **given):
        return self.find_any([name])

    def tap(self, name, **given):
        self.find_any([name])
        self.tapped.append(name)
        if name in ("Create account", "Nowhere yet", "Continue"):
            self.pages.pop(0)


PURPOSE = ["Friends. Calls have a soundboard.", "Continue"]


class FoundSpace(unittest.TestCase):
    def test_says_the_group_is_nowhere_yet_before_saying_what_the_space_is_for(self):
        founder = Founder(["Discord. A bot", "Nowhere yet. Start with an empty Space."], PURPOSE)
        acts.found_space(founder, "pass")
        self.assertEqual(founder.tapped, ["Create account", "Nowhere yet", "Friends.", "Continue"])

    def test_goes_straight_to_the_purpose_where_the_server_copies_nothing(self):
        founder = Founder(PURPOSE)
        acts.found_space(founder, "pass")
        self.assertEqual(founder.tapped, ["Create account", "Friends.", "Continue"])


class Viewer:
    """A friend on the call's screen, with or without the other's shared screen already on it."""

    platform, name, phone = "web", "dee", False

    def __init__(self, button=False, showing=()):
        self.shown, self.showing, self.tapped = ["Turn on camera"] + (["Watch cas's screen"] if button else []), showing, []

    def visible(self):
        return [{"name": name} for name in self.shown]

    def ask(self, what, **given):
        return [[who, 7] for who in self.showing]

    def tap(self, name, **given):
        self.tapped.append(name)


class Watch(unittest.TestCase):
    CAS = types.SimpleNamespace(name="cas", number=1)

    def test_asks_to_see_a_share_that_waits_for_it(self):
        viewer = Viewer(button=True)
        acts.watch(viewer, self.CAS)
        self.assertEqual(viewer.tapped, ["Watch cas's screen"])

    def test_asks_nothing_when_the_share_is_already_shown(self):
        viewer = Viewer(showing=[1])
        acts.watch(viewer, self.CAS)
        self.assertEqual(viewer.tapped, [])


class Restarted:
    """A phone stopped in a call: started anew, the app stands behind its question whether to go back."""

    platform, name, phone = "ios", "cas", True

    def __init__(self):
        self.shown = ["general", "Rejoin the call?", "Not now"]

    def ask(self, what, **given):
        pass

    def find(self, name, **given):
        if name not in self.shown:
            raise acts.FriendError(f"{name} not seen")

    def tap(self, name, **given):
        self.find(name)
        self.shown = ["general"]

    def gone(self, name, **given):
        assert name not in self.shown


class Recover(unittest.TestCase):
    def test_says_not_now_to_the_question_left_by_the_stop(self):
        phone = Restarted()
        acts.recover(phone)
        self.assertEqual(phone.shown, ["general"])


class Sharer:
    """A Mac app behind another window: a click only brings it forward, as macOS does."""

    platform, name, phone = "macos", "cas", False

    def __init__(self):
        self.in_front, self.sharing = False, True

    def ask(self, what, **given):
        self.in_front = self.in_front or what == "foreground"

    def visible(self):
        return [{"name": "Leave call", "role": "button"}]

    def find(self, **given):
        return {"name": given.get("name"), "x": 0, "y": 0}

    def find_any(self, names, timeout=10):
        return names[0]

    def look(self, why):
        self.in_front = False

    def tap(self, name, **given):
        if name == "Stop sharing" and self.in_front:
            self.sharing = False
        self.in_front = True
        return {"x": 0, "y": 0}

    def gone(self, name):
        if self.sharing:
            raise acts.FriendError(f"{name} is still there")


class StopSharing(unittest.TestCase):
    def test_comes_back_to_the_app_before_pressing_the_button(self):
        sharer = Sharer()
        acts.stop_sharing(sharer)
        self.assertFalse(sharer.sharing)


if __name__ == "__main__":
    unittest.main()
