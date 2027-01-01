# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The Mac friend's own thinking, tried without a Mac: reading the tree, typing, and answering the system's questions."""
import json
import subprocess
import shutil
import sys
import tempfile
import time
import types
import unittest
import wave
from pathlib import Path
from unittest import mock

import numpy as np
from PIL import Image

HELPERS = str(Path(__file__).resolve().parent.parent / "friend")
sys.path.insert(0, HELPERS)
import eyes  # noqa: E402
import mac_tree  # noqa: E402
from mac_input import Hand, combination, strokes  # noqa: E402
from mac_questions import Questions  # noqa: E402
from mac_sound import EARS, MOUTH, Recording, Sound, mix  # noqa: E402

sys.path.insert(0, str(Path(HELPERS).parent))
from slimlab import media  # noqa: E402
from slimlab.steps import Steps  # noqa: E402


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


class Clips(unittest.TestCase):
    def heard(self, samples):
        with tempfile.TemporaryDirectory() as folder:
            (Path(folder) / "ears.s16").write_bytes(samples)
            (Path(folder) / "sound.json").write_text(json.dumps({"rate": 16000, "starts": {"ears": 0}}))
            return media.clip_heard(Path(folder))

    def test_the_clip_is_told_from_silence_and_from_another_sentence(self):
        with wave.open(HELPERS + "/sounds/plain.wav") as file:
            clip = file.readframes(file.getnframes())
        self.assertGreater(self.heard(bytes(40000) + clip + bytes(90000)), 0.9)
        self.assertLess(self.heard(bytes(200000)), 0.3)
        half = len(clip) // 4 * 2
        self.assertLess(self.heard(bytes(40000) + clip[half:][::-1] + bytes(90000)), 0.6)


class Reading(unittest.TestCase):
    def way(self, **works):
        def read(way, image, dx, dy):
            told = works.get(way.split()[-1], [])
            if isinstance(told, str):
                raise RuntimeError(told)
            return [{"name": name} for name in told]

        eyes.way_to_read.cache_clear()
        with mock.patch.object(eyes, "_read", read), mock.patch.object(eyes.sys, "platform", "darwin"), mock.patch.object(eyes.shutil, "which", lambda _: "there"):
            return eyes.way_to_read()[0]

    def test_a_way_that_tells_nothing_or_breaks_is_passed_over(self):
        self.assertEqual("accurate", self.way(accurate=["Username"], fast=["Username"]))
        self.assertEqual("accurate without a card", self.way(accurate=[], card=["Username"]))
        self.assertEqual("tesseract", self.way(accurate="None", card="None", tesseract=["Username"], fast=["Username"]))
        self.assertEqual("fast", self.way(accurate="None", card="None", fast=["Usemame"]))

    def test_a_mac_that_cannot_read_says_so(self):
        with self.assertRaisesRegex(RuntimeError, "no context"):
            self.way(card="no context")
        eyes.way_to_read.cache_clear()
        with mock.patch.object(eyes, "_read", side_effect=RuntimeError("no context")), mock.patch.object(eyes.sys, "platform", "darwin"):
            self.assertEqual([], eyes.words(Image.new("RGB", (20, 20))))
        self.assertIn("no context", eyes.trouble[0])
        eyes.way_to_read.cache_clear()
        eyes.trouble.clear()


class Start(unittest.TestCase):
    """macos.py's waiting for a window, with a clock and windows of our own."""

    def wait(self, line, ends=None):
        clock = [0.0]
        api = types.SimpleNamespace(windows=lambda: [{"pid": 7, "layer": 0, "w": w, "h": 500} for w in next(shown for at, shown in reversed(line) if clock[0] >= at)])
        with mock.patch.dict(sys.modules, {"mac_api": api}):
            import macos
            alone = types.SimpleNamespace(pid=7, questions=types.SimpleNamespace(answer=lambda: None), do_alive=lambda: ends is None or clock[0] < ends)
            alone._window = lambda: next((w for w in api.windows() if w["w"] >= macos.WIDE), None)
            passing = types.SimpleNamespace(monotonic=lambda: clock[0], sleep=lambda s: clock.__setitem__(0, clock[0] + s))
            with mock.patch.object(macos, "time", passing), mock.patch.object(macos, "mac_api", api):
                try:
                    return macos.Driver._settled(alone)
                finally:
                    self.took = clock[0]

    def test_only_the_window_that_stays_counts(self):
        shown = self.wait([(0, []), (0.5, [800]), (1, [360]), (3, []), (3.2, [1200])])
        self.assertEqual([[], [[800, 500]], [[360, 500]], [], [[1200, 500]]], [w for _, w in shown])
        self.assertGreater(self.took, 6)

    def test_an_app_that_ends_is_told_as_that(self):
        with self.assertRaisesRegex(Exception, "ended by itself 2.*800.*360"):
            self.wait([(0, []), (0.5, [800]), (1, [360]), (2, [])], ends=2.1)


class Pale(unittest.TestCase):
    """A field whose pale words show only when it is read alone, as tesseract read the real window."""

    def driver(self, shows):
        with mock.patch.dict(sys.modules, {"mac_api": types.SimpleNamespace()}):
            import macos
        field = {"role": "field", "name": "", "value": "", "x": 400, "y": 369, "w": 400, "h": 24}
        did = []
        word = lambda: [{"role": "text", "name": "chat .example", "x": 402, "y": 373, "w": 110, "h": 14}] if shows(did) else []
        me = macos.Driver.__new__(macos.Driver)
        me.by_picture = False
        me.words, me.field_words, me.seen = lambda: [], lambda fields, scale=2: word(), lambda: [field]
        me.do_tap, me.copy = lambda **what: did.append("tap"), lambda text: None
        me.do_key, me.do_type = lambda key: did.append("paste"), lambda text, delay=0.02: did.append("type")
        return macos, me, did

    def paste(self, shows):
        macos, me, did = self.driver(shows)
        with mock.patch.object(macos.time, "sleep", lambda s: None):
            return me.do_paste("127.0.0.1", name="chat.example", role="field"), did

    def test_the_field_is_found_by_its_own_picture(self):
        _, me, _ = self.driver(lambda did: True)
        self.assertEqual([369], [f["y"] for f in me.matches("chat.example", "field")])

    def test_a_paste_that_lands_is_left_at_that(self):
        self.assertEqual(("pasted", ["tap", "paste"]), self.paste(lambda did: "paste" not in did))

    def test_an_empty_field_after_a_paste_is_typed_into_and_told(self):
        self.assertEqual(("typed, the paste left the field empty", ["tap", "paste", "tap", "type"]), self.paste(lambda did: "type" not in did))

    def test_a_field_that_takes_nothing_fails(self):
        with self.assertRaisesRegex(Exception, "neither a paste nor typing"):
            self.paste(lambda did: True)


@unittest.skipUnless(shutil.which("sox"), "needs sox")
class EveryChannel(unittest.TestCase):
    def peak(self, device, wide, channel):
        with tempfile.TemporaryDirectory() as folder:
            frames = np.zeros((1600, wide), np.int16)
            frames[:, channel] = 16000
            path = str(Path(folder) / "wide.wav")
            with wave.open(path, "wb") as file:
                file.setnchannels(wide)
                file.setsampwidth(2)
                file.setframerate(16000)
                file.writeframes(frames.tobytes())
            heard = subprocess.run(["sox", "-q", "-D", path, "-t", "raw", "-e", "signed", "-b", "16", "-c", "1", "-", *mix(device)], capture_output=True, check=True).stdout
        return int(np.abs(np.frombuffer(heard, np.int16)).max())

    def test_the_ears_hear_a_sound_on_any_channel_of_their_wire(self):
        self.assertEqual([self.peak(EARS, 16, channel) for channel in (0, 1, 2, 15)], [8000] * 4)
        self.assertEqual([self.peak(MOUTH, 2, channel) for channel in (0, 1)], [8000] * 2)


class SaidTwice(unittest.TestCase):
    def talk(self, *reports):
        friend = lambda name: types.SimpleNamespace(name=name, files=Path(name), ask=lambda *_, **__: None)
        steps = object.__new__(Steps)
        steps.both, steps.story, steps.seed = [friend("a"), friend("b")], types.SimpleNamespace(recorder=None), lambda: 1
        with mock.patch.multiple(media, report=mock.Mock(side_effect=list(reports)), speak=mock.Mock()), mock.patch.object(time, "sleep"):
            with mock.patch.object(media, "sentence", mock.Mock(return_value=Path("s.wav")), create=True):
                return steps.talk("part", 1)

    def test_a_sentence_the_speaker_never_said_is_said_again(self):
        told = self.talk({"ok": False, "a>b": media.UNSAID}, {"ok": True, "a>b": "1 of 1 recognised"})
        self.assertTrue(told["ok"])
        self.assertIn("said twice", told)

    def test_a_sentence_that_was_said_and_not_heard_stays_a_failure(self):
        self.assertFalse(self.talk({"ok": False, "a>b": "0 of 1 recognised"}, AssertionError("said again"))["ok"])


class ClipTrouble(unittest.TestCase):
    def test_the_reason_the_app_wrote_is_kept(self):
        lines = ["x", "WARNING [voice] A soundboard clip could not play", "PlatformException(play_failed, 1954115647)", "", "y"]
        self.assertEqual(media.clip_trouble(lines)[1], "PlatformException(play_failed, 1954115647)")
        self.assertEqual(media.clip_trouble(["quiet"]), [])


if __name__ == "__main__":
    unittest.main()
