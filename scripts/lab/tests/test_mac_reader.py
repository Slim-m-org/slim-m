# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The reading run, against an app that lives, one that ends and one whose updates are refused."""
import itertools
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(HERE))

import mac_reader


class App:
    def __init__(self, ends_at=(), refused=None):
        self.ends_at, self.words, self.count, self.starts = set(ends_at), refused or {}, 0, 0

    def ask(self, what, quiet=False, **given):
        if what == "alive":
            self.count += 1
            return self.count not in self.ends_at
        return {"pid": 7, "refused": self.words}[what]

    def start(self, fresh):
        self.starts += 1

    def key(self, key):
        pass


class Reading:
    def __init__(self, pid, folder, number):
        pass

    def end(self):
        return 500


def watched(app, act=lambda: None, minutes=3):
    ticks = itertools.count(0, 10)
    with mock.patch.object(mac_reader, "rounds", lambda *_: (("a picture comes", act) for _ in itertools.count())), mock.patch.object(mac_reader.acts, "open_channel"):
        return mac_reader.watch(app, None, None, None, minutes, clock=lambda: next(ticks), reader=Reading)


class Settled(unittest.TestCase):
    def test_a_channel_that_opens_late_is_tried_again_and_one_that_never_does_fails(self):
        missed = mac_reader.FriendError("not seen")
        with mock.patch.object(mac_reader.acts, "names", return_value=["general"]), mock.patch.object(mac_reader.acts, "open_channel", side_effect=[missed, None]) as opened:
            mac_reader.settle(App())
            self.assertEqual(opened.call_count, 2)
            opened.side_effect = missed
            with self.assertRaises(mac_reader.FriendError):
                mac_reader.settle(App())


class Menu(unittest.TestCase):
    def counted(self, **find):
        cas, seen = mock.Mock(), {"in the tree": 0, "not in the tree": 0, "of those squashed": 0}
        cas.find.configure_mock(**find)
        mac_reader.message_menu(cas, "birch words 1", seen)
        self.assertEqual(cas.tap.call_args, mock.call(name="Reply", exact=True, by="picture"))
        return list(seen.values())

    def test_a_menu_that_the_tree_lacks_is_counted_and_the_reply_still_begins(self):
        self.assertEqual(self.counted(side_effect=mac_reader.FriendError("not seen")), [0, 1, 0])
        self.assertEqual(self.counted(return_value={"h": 30}), [1, 0, 0])
        self.assertEqual(self.counted(return_value={"h": 1}), [1, 0, 1])


class Played(unittest.TestCase):
    def test_a_round_ends_in_a_reply_and_one_picture_each_way_and_right_clicks_only_words(self):
        whats = [what for what, _ in itertools.islice(mac_reader.rounds(None, None, None, None), 9)]
        self.assertEqual(whats[:5], ["words go both ways", "the other one reacts", "a reply is begun from the menu", "a picture is sent", "a picture comes"])


class Watched(unittest.TestCase):
    def test_an_app_that_lives_held(self):
        text, held = mac_reader.verdict(watched(App()))
        self.assertTrue(held, text)

    def test_an_app_that_ends_is_started_again_and_counted(self):
        app = App(ends_at=(2, 5))
        told = watched(app)
        self.assertEqual((len(told["crashes"]), app.starts, told["reads"]), (2, 2, 1500))
        self.assertFalse(mac_reader.verdict(told)[1])

    def test_escape_follows_only_the_try_that_failed(self):
        app, outcomes = App(), iter([mac_reader.FriendError("once")])
        app.key = mock.Mock()

        def act():
            if error := next(outcomes, None):
                raise error

        watched(app, act)
        app.key.assert_called_once()

    def test_a_refused_update_is_enough_to_fail(self):
        told = watched(App(refused={"Nodes left pending by the update: 9": 1}))
        self.assertIn("BROKE", mac_reader.verdict(told)[0])

    def test_acts_that_never_worked_prove_nothing(self):
        def fails():
            raise mac_reader.FriendError("not seen")

        text, held = mac_reader.verdict(watched(App(), fails))
        self.assertFalse(held)
        self.assertIn("too little was tried", text)

    def test_an_app_that_does_not_come_back_still_has_its_table(self):
        app = App(ends_at=(2,))
        app.start = mock.Mock(side_effect=mac_reader.FriendError("no window"))
        told = watched(app)
        self.assertEqual((len(told["crashes"]), told["reads"], told["not started again"]), (1, 500, "no window"))
        self.assertFalse(mac_reader.verdict(told)[1])


if __name__ == "__main__":
    unittest.main()
