# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The Mac friend's own thinking, tried without a Mac: reading the tree, typing, and answering the system's questions."""
import json
import sys
import tempfile
import time
import types
import unittest
from pathlib import Path
from unittest import mock

HELPERS = str(Path(__file__).resolve().parent.parent / "friend")
sys.path.insert(0, HELPERS)
import eyes  # noqa: E402
import mac_tree  # noqa: E402
from mac_input import Hand, combination, strokes  # noqa: E402
from mac_questions import Questions  # noqa: E402
from mac_sound import Recording, Sound  # noqa: E402


def part(role, x=0, y=0, w=50, h=20, children=(), **facts):
    return {"AXRole": role, "AXPosition": (x, y), "AXSize": (w, h), "AXChildren": list(children), **{"AX" + k: v for k, v in facts.items()}}


class FakeMac:
    """Remembers what the hand did, and shows the windows it is told to."""

    def __init__(self, windows=(), trees=None):
        self.shown, self.trees, self.did = list(windows), trees or {}, []

    def windows(self):
        return self.shown

    def app(self, pid):
        return pid

    def get(self, element, name):
        return self.trees.get(element, []) if name == "AXWindows" else None

    def attributes(self, element):
        return element

    def pointer(self, kind, x, y, right=False):
        self.did.append((kind, x, y, right))

    def key(self, code, down, held=(), text=None):
        self.did.append((code, down, tuple(held), text))


class Tree(unittest.TestCase):
    def walk(self, *roots, every=False):
        return mac_tree.walk(list(roots), lambda one: one, lambda one: one.get("AXFocused", False), every)

    def test_words_of_a_text_stand_in_its_value(self):
        told = self.walk(part("AXGroup", children=[part("AXStaticText", Value="hello"), part("AXButton", Title="Send", Description="Send")]))
        self.assertEqual([("text", "hello", ""), ("button", "Send", "")], [(i["role"], i["name"], i["value"]) for i in told])

    def test_order_is_the_order_of_reading(self):
        tree = part("AXGroup", children=[part("AXGroup", children=[part("AXButton", Title="a"), part("AXButton", Title="b")]), part("AXButton", Title="c")])
        self.assertEqual(["a", "b", "c"], [i["name"] for i in self.walk(tree)])

    def test_switches_fields_and_secrets(self):
        on, field, secret = self.walk(part("AXCheckBox", Subrole="AXSwitch", Title="Wifi", Value=1), part("AXTextField", Value="abc", Focused=True), part("AXTextField", Subrole="AXSecureTextField", Value="xx"))
        self.assertEqual(("switch", "true", ""), (on["role"], on["checked"], on["value"]))
        self.assertEqual(("field", "abc", True), (field["role"], field["value"], field["focused"]))
        self.assertEqual("", secret["value"])

    def test_what_went_away_or_has_no_place_is_left_out(self):
        self.assertEqual([], self.walk({}, {"AXRole": "AXButton", "AXTitle": "x"}, part("AXButton", w=0, Title="y"), part("AXGroup")))
        self.assertEqual(1, len(self.walk(part("AXGroup"), every=True)))

    def test_outside_the_window_is_not_seen(self):
        items = self.walk(part("AXButton", y=10, Title="in"), part("AXButton", y=900, Title="below"))
        self.assertEqual(["in"], [i["name"] for i in mac_tree.inside(items, (0, 0, 800, 600))])

    def test_nameless_fields_are_told_apart_by_the_words_seen(self):
        fields = self.walk(part("AXTextField", 100, 100, 300, 40), part("AXTextField", 100, 200, 300, 40))
        word = lambda name, x, y: {"role": "text", "name": name, "value": "", "x": x, "y": y, "w": 80, "h": 14}
        words = [word("Username", 104, 80), word("Password", 110, 212), word("Create account", 180, 300)]
        self.assertEqual([100], [f["y"] for f in mac_tree.by_hint(fields, words, "Username")])
        self.assertEqual([200], [f["y"] for f in mac_tree.by_hint(fields, words, "Password")])
        self.assertEqual([], mac_tree.by_hint(fields, words, "Invite code"))


class Typing(unittest.TestCase):
    def test_letters_signs_and_what_no_key_has(self):
        self.assertEqual([(0, False, None), (0, True, None), (44, True, None), (36, False, None), (0, False, "é")], list(strokes("aA?\né")))

    def test_control_is_command_on_a_mac(self):
        self.assertEqual((("Command",), 9), combination("Control+v"))
        self.assertEqual(((), 53), combination("Escape"))

    def test_held_keys_go_down_first_and_up_last(self):
        mac = FakeMac()
        Hand(mac).press(9, ("Command",))
        self.assertEqual([(55, True, ("Command",), None), (9, True, ("Command",), None), (9, False, ("Command",), None), (55, False, (), None)], mac.did)


class Asked(unittest.TestCase):
    def ask(self, owner, *buttons):
        window = {"owner": owner, "pid": 7, "layer": 8, "title": "", "x": 100, "y": 100, "w": 260, "h": 200}
        tree = part("AXWindow", 100, 100, 260, 200, [part("AXStaticText", 110, 110, 200, 20, Value="“slim-m” would like to use the microphone"), *buttons])
        mac = FakeMac([window], {7: [tree]})
        questions = Questions(mac, types.SimpleNamespace(hand=Hand(mac), pid=1))
        questions.answer()
        return mac, questions

    def test_yes_comes_first(self):
        mac, questions = self.ask("UserNotificationCenter", part("AXButton", 110, 250, 100, 20, Title="Don’t Allow"), part("AXButton", 230, 250, 100, 20, Title="Allow"))
        self.assertEqual(("down", 280, 260, False), mac.did[1])
        self.assertEqual("Allow", questions.told[0]["answered"])
        self.assertIn("microphone", questions.told[0]["asked"])

    def test_a_question_is_not_pressed_again_at_once(self):
        mac, questions = self.ask("UserNotificationCenter", part("AXButton", 230, 250, 100, 20, Title="Allow"))
        questions.answer()
        self.assertEqual(1, len(questions.told))

    def test_a_notice_is_left_alone_and_so_are_other_programs(self):
        self.assertEqual([], self.ask("Notification Center", part("AXButton", 110, 250, 100, 20, Title="Close"))[0].did)
        self.assertEqual([], self.ask("Finder", part("AXButton", 110, 250, 100, 20, Title="OK"))[0].did)
        mac, questions = self.ask("SomeNewAgent", part("AXButton", 110, 250, 100, 20, Title="Cancel"))
        self.assertEqual(([], None), (mac.did, questions.told[0]["answered"]))


class Ears(unittest.TestCase):
    def test_the_first_sample_has_its_time_although_pieces_come_late(self):
        """A device that begins 0.3 s after it was asked and hands over its sound in lumps."""
        device = "import sys, time\ntime.sleep(0.3)\nfor _ in range(4):\n    time.sleep(0.25)\n    sys.stdout.buffer.write(bytes(8000)); sys.stdout.flush()\ntime.sleep(9)"
        with tempfile.TemporaryDirectory() as folder:
            sound, asked = Sound(), time.time()
            sound.folder = Path(folder)
            sound.recordings = {"ears": Recording("", Path(folder) / "ears.s16", [sys.executable, "-c", device])}
            time.sleep(2.2)
            starts = sound.stop()
            facts = json.loads((Path(folder) / "sound.json").read_text())
            self.assertEqual(32000, (Path(folder) / "ears.s16").stat().st_size)
        self.assertTrue(0.25 < starts["ears"] - asked < 0.9, starts["ears"] - asked)
        self.assertLess(abs(facts["missing_s"]["ears"]), 0.2)


class Reading(unittest.TestCase):
    def way(self, **works):
        def vision(image, dx, dy, way):
            told = works.get(way.split()[-1], [])
            if isinstance(told, str):
                raise RuntimeError(told)
            return [{"name": name} for name in told]

        eyes.way_to_read.cache_clear()
        with mock.patch.object(eyes, "_vision", vision):
            return eyes.way_to_read()

    def test_a_way_that_tells_nothing_or_breaks_is_passed_over(self):
        self.assertEqual("accurate", self.way(accurate=["Username"], fast=["Username"]))
        self.assertEqual("accurate without a card", self.way(accurate=[], card=["Username"]))
        self.assertEqual("fast", self.way(accurate=[], card="no context", fast=["Username"]))

    def test_a_mac_that_cannot_read_says_so(self):
        with self.assertRaisesRegex(RuntimeError, "no context"):
            self.way(card="no context")


if __name__ == "__main__":
    unittest.main()
