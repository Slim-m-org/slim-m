# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What iphone.py and ready.py make of a tree, a keyboard, a window of iOS and a busy Mac. Runs anywhere: python3 -m unittest discover -s scripts/lab/friend/iphone"""
import os
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from PIL import Image

os.environ.setdefault("IPHONE", "test")
HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent), str(HERE.parent.parent)]
import driver  # noqa: E402
import iphone  # noqa: E402
import iphone_story  # noqa: E402
import ready  # noqa: E402
from driver import NotSeen  # noqa: E402
from slimlab import acts, relay  # noqa: E402
from slimlab.friend import Friend  # noqa: E402


def thing(kind, label="", box=(0, 0, 100, 40), depth=2, **more):
    return {"type": kind, "label": label, "id": "", "title": "", "depth": depth, **dict(zip("xywh", box)), "enabled": True, "selected": False, **more}


TOP = thing(2, "slim-m", (0, 0, 402, 874), 0)
BOARD = [thing(19, "", (0, 583, 402, 291), 3)] + [thing(20, sign, (10 + 35 * n, 600, 30, 40), 4) for n, sign in enumerate("abc")] + [thing(9, "shift", (5, 700, 40, 40), 4), thing(20, "space", (100, 800, 200, 40), 4)]


class Phone(iphone.Driver):
    """The friend with a tree from the test; keeps what the finger was told."""

    def __init__(self, tree, home=()):
        super().__init__()
        self.now, self.home, self.did = tree, list(home), []
        self.finger = mock.Mock(ask=self.finger_ask)

    def finger_ask(self, what, app=None, **more):
        if what == "tree":
            return self.home if app == iphone.HOME else self.now
        self.did.append((what, more))
        return True


class Tree(unittest.TestCase):
    def names(self, *things):
        return [i["name"] for i in Phone([TOP, *things]).elements()]

    def test_only_what_a_person_sees(self):
        self.assertEqual(self.names(thing(9, "Send"), thing(9, "below", (0, 900, 100, 40)), thing(1), thing(48, "flat", (0, 0, 100, 0))), ["Send"])

    def test_nothing_behind_or_on_the_keyboard(self):
        self.assertEqual(self.names(thing(9, "Send", (300, 500, 40, 40)), thing(9, "hidden", (300, 700, 40, 40)), *BOARD), ["Send"])
        self.assertEqual(len(Phone([TOP, thing(1), *BOARD]).elements(every=True)), 2 + len(BOARD))

    def test_a_password_is_never_told(self):
        field = Phone([TOP, thing(50, "Password", value="secret")]).elements()[0]
        self.assertEqual((field["role"], field["value"]), ("field", ""))

    def test_the_cursor(self):
        fields = [thing(49, "one", (0, 0, 100, 40)), thing(49, "two", (0, 100, 100, 40))]
        phone = Phone([TOP, *fields, *BOARD])
        phone.click(50, 120)
        self.assertEqual([i["focused"] for i in phone.elements()], [False, True])
        fields[0]["focus"], fields[1]["focus"] = True, False
        self.assertEqual([i["focused"] for i in phone.elements()], [True, False])

    def test_a_field_without_a_name_goes_by_its_hint(self):
        self.assertEqual(self.names(thing(49, hint="chat.example")), ["chat.example"])


class Windows(unittest.TestCase):
    def ask(self, *buttons):
        phone = Phone([TOP], [TOP, thing(7, "Microphone?", (50, 300, 300, 200), 5), *[thing(9, name, (60, 320 + 50 * n, 200, 40), 6) for n, name in enumerate(buttons)], thing(9, "Allow", depth=5)])
        with mock.patch.object(iphone.time, "sleep"):
            return phone.do_answered()[0]["button"], phone.did

    def test_a_person_says_yes(self):
        name, did = self.ask("Don\u2019t Allow", "Allow")
        self.assertEqual((name, did), ("Allow", [("tap", {"x": 160, "y": 390})]))

    def test_only_while_using_comes_before_the_rest(self):
        self.assertEqual(self.ask("Allow", "Allow While Using App")[0], "Allow While Using App")

    def test_iphone_wants_to_keep_the_password(self):
        phone = Phone([TOP, thing(9, "Not Now", (100, 700, 100, 40)), thing(9, "Not now", (0, 0, 100, 40))])
        with mock.patch.object(iphone.time, "sleep"):
            phone.elements()
        self.assertEqual(phone.did, [("tap", {"x": 150, "y": 720})])

    def test_a_strange_window_is_kept_but_not_touched(self):
        self.assertEqual(self.ask("Erase"), (None, []))


class Fingers(unittest.TestCase):
    def test_the_right_button_is_a_long_press(self):
        phone = Phone([TOP])
        phone.click(5, 6, button=3)
        phone.click(5, 6)
        self.assertEqual(phone.did, [("tap", {"x": 5, "y": 6, "hold": 0.8}), ("tap", {"x": 5, "y": 6})])

    def test_types_on_the_screen_when_xctest_sees_no_cursor(self):
        phone = Phone([TOP, *BOARD])
        asked = phone.finger_ask

        def refuse(what, **more):
            if what == "type":
                raise NotSeen("type: Neither element nor any descendant has keyboard focus")
            return asked(what, **more)
        phone.finger.ask = refuse
        phone.do_type("b a")
        self.assertEqual([round(more["x"]) for _, more in phone.did], [60, 200, 25])
        with self.assertRaises(NotSeen):
            phone.do_type("?")

    def test_other_trouble_while_typing_is_told(self):
        phone = Phone([TOP])
        phone.finger.ask = mock.Mock(side_effect=NotSeen("type: the app is gone"))
        with self.assertRaises(NotSeen):
            phone.do_type("a")


class Ready(unittest.TestCase):
    def test_the_usual_phone_on_the_newest_system(self):
        def listed(**runtimes):
            return {"devices": {f"com.apple.CoreSimulator.SimRuntime.{name.replace('_', '-')}": [{"name": n, "udid": f"{name}/{n}"} for n in names] for name, names in runtimes.items()}}
        both = listed(iOS_26_4=["iPhone 17", "iPhone 17 Pro"], iOS_27_2=["iPhone Duo", "iPhone 17"], watchOS_13_0=["Apple Watch"])
        self.assertEqual(ready.pick(both, "iPhone 17")[1], "iOS_27_2/iPhone 17")
        self.assertEqual(ready.pick(listed(iOS_9_3=["iPhone 6"], iOS_27_2=["iPhone Air"]), "iPhone 17")[1], "iOS_27_2/iPhone Air")
        with self.assertRaises(SystemExit):
            ready.pick(listed(watchOS_13_0=["Apple Watch"]))

    def test_no_films_in_either_form_of_the_plan(self):
        plan = ready.quieten({"TestConfigurations": [{"TestTargets": [{"TestBundlePath": "x"}]}], "Driver": {"TestBundlePath": "y"}, "__xctestrun_metadata__": {"FormatVersion": 2}})
        for part in (plan["Driver"], plan["TestConfigurations"][0]["TestTargets"][0]):
            self.assertEqual((part["SystemAttachmentLifetime"], part["PreferredScreenCaptureFormat"]), ("keepNever", "screenshots"))
        self.assertEqual(plan["__xctestrun_metadata__"], {"FormatVersion": 2})

    TOP_SAYS = "CPU usage: 90.1% user, 9.9% sys, 0.0% idle\nCOMMAND %CPU\nold 1.0\n\nCPU usage: 20.5% user, 9.5% sys, 70.0% idle \nPhysMem: 6G used\n\nCOMMAND          %CPU\nmds_stores       41.2\nBackboard Server 9.0\n"

    def test_who_keeps_the_mac_busy(self):
        with mock.patch.object(ready.subprocess, "run", return_value=mock.Mock(stdout=self.TOP_SAYS)):
            self.assertEqual(ready.busy(), (70.0, [("mds_stores", "41.2"), ("Backboard Server", "9.0")]))

    def test_calm_means_several_looks_in_a_row(self):
        for looks, calm in (([60, 10, 60, 60, 60], True), ([10] * 40, False)):
            with mock.patch.object(ready, "busy", side_effect=[(idle, []) for idle in looks]), mock.patch.object(ready.time, "time", side_effect=range(0, 10000, 20)), mock.patch("builtins.print"):
                self.assertEqual(ready.calm(), calm)


class Camera(unittest.TestCase):
    """The made-up camera: a white bar an eighth of the picture wide."""

    def look(self, at, ground=60):
        picture = Image.new("L", (64, 36), ground)
        picture.paste(255, (at, 0, at + 8, 36))
        return picture

    def test_a_moving_a_standing_and_a_black_picture(self):
        told = lambda looks: iphone_story.movement(looks)[0]
        self.assertEqual(told([self.look(6 * n) for n in range(8)]), "moving")
        self.assertEqual(told([self.look(20)] * 8), "frozen")
        self.assertEqual(told([self.look(6 * n) for n in range(3)] + [self.look(18)] * 6), "frozen")
        self.assertEqual(told([Image.new("L", (64, 36), 0)] * 8), "flat")


class Sound(unittest.TestCase):
    def test_a_recording_knows_when_it_began(self):
        with tempfile.TemporaryDirectory() as folder:
            process = mock.Mock(stdout=mock.Mock(read1=mock.Mock(side_effect=[b"\0" * 3200, b"\0" * 3200, b""])))
            # The second block comes 50 ms late; the first one tells the true beginning.
            with mock.patch.object(iphone.subprocess, "Popen", return_value=process), mock.patch.object(iphone.time, "time", side_effect=[100.1, 100.25]):
                tape = iphone.Tape("wire", Path(folder) / "x.s16")
                self.assertEqual(round(tape.stop(), 3), 0.05)
            self.assertEqual(round(tape.start, 3), 100.0)

    def test_a_friend_that_leaves_stops_its_recording(self):
        with tempfile.TemporaryDirectory() as folder:
            phone, tape = Phone([TOP]), mock.Mock(start=1.0, stop=mock.Mock(return_value=0))
            phone.folder, phone.tapes = Path(folder), {"ears": tape}
            phone.close()
            phone.close()
            tape.stop.assert_called_once()


class SlowPhone(unittest.TestCase):
    """A phone that has just started: what may fail does not end anything, and what is needed is tried again."""

    def play(self, act, *answers):
        with mock.patch.object(ready, "simctl", side_effect=answers) as simctl, mock.patch("builtins.print"), mock.patch.object(ready.time, "sleep"):
            return act(), [call.args for call in simctl.call_args_list]

    def test_a_nicety_may_fail(self):
        told, calls = self.play(lambda: ready.nice("status_bar", "x"), NotSeen("no answer"), NotSeen("no answer"))
        self.assertEqual((told, len(calls)), (False, 2))

    def test_what_is_needed_gets_a_second_try_and_then_ends(self):
        self.assertEqual(self.play(lambda: ready.needed("install", "x", limit=1), NotSeen("busy"), "done")[0], "done")
        with self.assertRaises(SystemExit):
            self.play(lambda: ready.needed("install", "x", limit=1), NotSeen("busy"), NotSeen("busy"))

    def test_a_phone_that_does_not_come_up_is_started_again(self):
        _, calls = self.play(lambda: ready.start("x"), "", NotSeen("no answer"), "", NotSeen("is started already"), "")
        self.assertEqual([call[0] for call in calls], ["boot", "bootstatus", "shutdown", "boot", "bootstatus"])

    def test_waits_until_it_answers_quickly_twice(self):
        with mock.patch.object(ready.time, "time", side_effect=[0, 0, 0, 30, 30, 32, 32, 33, 33, 35, 35, 36, 36]):
            told, calls = self.play(lambda: ready.answers("x"), NotSeen("no answer in 30 s"), "0", "0")
        self.assertEqual((told, len(calls)), ("0", 3))

    def test_a_time_limit_is_told_like_any_other_failure(self):
        with mock.patch.object(iphone, "run", side_effect=iphone.subprocess.TimeoutExpired("xcrun", 1)), self.assertRaisesRegex(NotSeen, "spawn: no answer in 1 s"):
            iphone.simctl("spawn", "x", timeout=1)

    def test_settings_are_files_before_the_start(self):
        with tempfile.TemporaryDirectory() as data:
            file = Path(data) / "Library/Preferences/com.apple.keyboard.preferences.plist"
            file.parent.mkdir(parents=True)
            file.write_bytes(ready.plistlib.dumps({"kept": 1, "KeyboardPrediction": True}))
            ready.settle(data)
            held = ready.plistlib.loads(file.read_bytes())
            self.assertEqual((held["kept"], held["KeyboardPrediction"], held["DidShowContinuousPathIntroduction"]), (1, False, True))


class Waiting(unittest.TestCase):
    def test_one_slow_look_does_not_decide_that_it_is_not_there(self):
        arrived = thing(48, "hello")

        class Slow(Phone):
            def elements(self, every=False):
                found = super().elements(every)
                time.sleep(0.05)  # Longer than the whole time allowed; what was waited for comes during the first look.
                self.now = [TOP, arrived]
                return found

        self.assertEqual(Slow([TOP]).locate(name="hello", timeout=0.01, by="tree")["name"], "hello")

    def test_what_is_not_there_is_still_not_there(self):
        with self.assertRaises(NotSeen):
            Phone([TOP]).locate(name="hello", timeout=0.05, by="tree")
        with self.assertRaises(NotSeen):
            Phone([TOP, thing(9, "Skip")]).do_gone(name="Skip", timeout=0.05)

    def test_the_helper_knows_what_it_is_blocked_on(self):
        seen = []

        def program(*words, **more):
            seen.extend(name for name, _ in driver.WAITING)
            return b""

        with mock.patch.object(iphone, "run", program):
            iphone.simctl("addmedia", "x", "y")
        self.assertEqual(seen, ["simctl addmedia"])
        self.assertEqual(driver.WAITING, [])

    def test_a_silent_helper_is_reported_with_its_last_word(self):
        told = Friend.__new__(Friend)
        told.count, told.waiting = 4, (3, "paste_file: simctl addmedia (80 s)")
        self.assertEqual(told.silence(90), "no answer in 90 s; still busy with an earlier request, waiting at paste_file: simctl addmedia (80 s)")

    def test_only_noise_is_sent_away(self):
        listing = "PID\tStatus\tLabel\n12\t0\tcom.apple.chronod\n-\t0\tcom.apple.apsd\n13\t0\tcom.apple.assetsd\n14\t0\tUIKitApplication:top.npcserver.slimm[1]"
        self.assertEqual(ready.noisy(listing), ["com.apple.chronod"])
        self.assertEqual(ready.noisy("1\t0\tcom.apple.photoanalysisd\n2\t0\tcom.apple.photolibraryd"), ["com.apple.photoanalysisd"])


class BusyMac(unittest.TestCase):
    """One look takes seconds: waits grow with it, and a button behind the keyboard is brought into sight."""

    def test_waits_grow_with_the_time_one_look_takes(self):
        phone = Phone([TOP])
        self.assertEqual(phone.patience(10), 10)
        phone.look_s = 3
        self.assertEqual(phone.patience(10), 30)
        phone.look_s = 40
        self.assertEqual((phone.patience(10), phone.patience(40)), (55, 85))

    def test_the_page_is_pushed_up_until_the_button_shows(self):
        hidden, shown = [TOP, *BOARD], [TOP, thing(9, "Create account", (24, 400, 354, 44)), *BOARD]

        class Scrolls(Phone):
            def do_drag(self, x, y, x2, y2, hold=0.05, speed=800):
                self.did.append(("drag", y, y2))
                self.now = shown

        phone = Scrolls(hidden)
        with mock.patch.object(iphone.time, "sleep"):
            self.assertEqual(phone.do_reveal("Create account", "button"), 1)
        self.assertEqual(phone.did, [("drag", 349.8, 149.8)])

    def test_without_a_keyboard_nothing_is_pushed(self):
        phone = Phone([TOP])
        self.assertEqual(phone.do_reveal("Create account", "button"), 0)
        self.assertEqual(phone.did, [])


class TooSmall(unittest.TestCase):
    def test_a_button_of_the_call_told_as_a_speck(self):
        items = [{"role": "button", "name": "Share a screen", "x": 1.3, "y": 1.3, "w": 14.7, "h": 14.7}, {"role": "button", "name": "Mute", "x": 44, "y": 787, "w": 44, "h": 44},
                 {"role": "button", "name": "cas, view profile", "x": 0, "y": 0, "w": 24, "h": 14}]
        self.assertEqual(iphone_story.too_small(items), {"Share a screen": [1, 1, 15, 15]})


class Founding(unittest.TestCase):
    def test_the_founder_waits_for_the_question_that_slides_over_the_channels(self):
        friend = mock.Mock()
        iphone_story.account(friend, "pw", founder=True)
        did = [(name, kwargs.get("name")) for name, _, kwargs in friend.method_calls]
        self.assertEqual(did[-3:], [("tap", "Skip"), ("gone", "Skip"), ("find", "general")])


class Conclusion(unittest.TestCase):
    def test_a_round_that_breaks_off_leaves_the_others_and_the_table(self):
        def play(number, given):
            given.told.append([{"number": 1, "ok": True, "told": None}])
            if number == 1:
                raise RuntimeError("no Space")
        with tempfile.TemporaryDirectory() as folder:
            (Path(folder) / "iphone").write_text("x")
            with mock.patch.object(iphone_story, "play", play), mock.patch.object(iphone_story, "signal"), mock.patch("builtins.print"), mock.patch.object(iphone_story.traceback, "print_exc"), \
                    mock.patch.object(sys, "argv", ["story", folder, folder, folder + "/out", "--rounds", "2"]):
                self.assertEqual(iphone_story.main(), 1)
            rounds = iphone_story.json.loads((Path(folder) / "out/rounds.json").read_text())
        self.assertEqual([len(steps) for steps in rounds], [2, 1])
        self.assertEqual((rounds[0][1]["number"], "no Space" in rounds[0][1]["told"]), (2, True))

    def test_a_story_that_was_cut_off_is_no_success(self):
        with tempfile.TemporaryDirectory() as folder:
            place = Path(folder)
            (place / "iphone").write_text("x")
            for play, code in ((lambda number, given: given.told.append([{"number": 2, "ok": True, "told": None}]), 0), (mock.Mock(side_effect=iphone_story.CutOff), 1)):
                with mock.patch.object(iphone_story, "play", play), mock.patch.object(iphone_story, "signal"), mock.patch.object(iphone_story, "summary"), mock.patch("builtins.print"), \
                        mock.patch.object(sys, "argv", ["story", folder, folder, str(place / "out")]):
                    self.assertEqual(iphone_story.main(), code)


class Repairs(unittest.TestCase):
    def test_after_a_failed_step_the_phone_app_is_started_anew(self):
        friend = mock.Mock(phone=True)
        acts.recover(friend)
        self.assertEqual([mock.call("stop"), mock.call("start", within=300)], friend.ask.call_args_list)

    def test_the_call_chat_is_left_before_asking_whether_the_app_is_in_the_call(self):
        app, shows = mock.Mock(), ["Back to call"]
        app.visible.side_effect = lambda: [{"name": name} for name in shows]
        app.tap.side_effect = lambda **_: shows.__setitem__(0, "Leave call")
        steps = iphone_story.PhoneSteps(mock.Mock(), app, mock.Mock())
        self.assertTrue(steps.app_in_call())
        app.tap.assert_called_once_with(name="Back to call", role="button")

    def test_loss_on_a_stream_is_counted(self):
        line = relay.Line()
        line.loss = 100
        line.stream(10, "up")
        self.assertEqual(1, line.passed["lost"])


if __name__ == "__main__":
    unittest.main()
