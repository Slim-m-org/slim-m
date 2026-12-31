# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The key probe's judging, menu and held keys, tried without a Mac."""
import sys
import types
import unittest
from pathlib import Path
from unittest import mock

LAB = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(LAB))
import mac_keys  # noqa: E402

COMMAND = 0x100000


def quartz():
    names = ["kCGEventFlagMaskShift", "kCGEventFlagMaskAlternate", "kCGEventFlagMaskControl"]
    fake = mock.MagicMock()
    fake.kCGEventFlagMaskCommand = COMMAND
    for n, name in enumerate(names, 1):
        setattr(fake, name, n << 17)
    return {"Quartz": fake, "ApplicationServices": mock.MagicMock(), "AppKit": mock.MagicMock(), "Foundation": mock.MagicMock()}


class HeldKeys(unittest.TestCase):
    def test_a_held_key_names_its_side_and_the_probe_can_leave_that_out(self):
        with mock.patch.dict(sys.modules, quartz()):
            sys.modules.pop("mac_api", None)
            import mac_api
            bench = mac_keys.Bench(mac_api, None, None)
            self.assertEqual(COMMAND | 0x8, mac_api.FLAGS["Command"])
            bench.held("plain")
            self.assertEqual(COMMAND, mac_api.FLAGS["Command"])
            bench.held("real")
            self.assertEqual(COMMAND | 0x8, mac_api.FLAGS["Command"])


class Judging(unittest.TestCase):
    def test_copy_and_picture_must_agree(self):
        self.assertEqual("ok", mac_keys.verdict("new.text", "new.text", ["new.text"]))
        self.assertEqual("ok", mac_keys.verdict("", "", ["chat.example"]))
        self.assertTrue(mac_keys.verdict("new.text", "old.wordsnew.text", ["old.wordsnew.text"]).startswith("?"))
        self.assertTrue(mac_keys.verdict("pasted.example", "old.words", ["old.words"]).startswith("FAIL"))
        self.assertTrue(mac_keys.verdict("", "", ["old.word"]).startswith("?"))

    def test_the_table_has_one_line_for_each_sequence(self):
        results = [{"row": row, "program": "bare", "variant": variant, "result": "ok"} for row, variant, *_ in mac_keys.steps()]
        lines = mac_keys.table(results, ["textedit", "bare", "ours"]).split("\n")
        self.assertEqual(2 + len(mac_keys.KEYS) * len(mac_keys.GAPS) + len(mac_keys.MENU), len(lines))
        self.assertEqual("| menu Paste into empty | - | - | ok | - | - | - |", lines[-1])


class Menu(unittest.TestCase):
    def api(self, enabled):
        tree = {"app": {"AXMenuBar": "bar"}, "bar": {"AXChildren": ["edit"]}, "edit": {"AXTitle": "Edit", "AXChildren": ["menu"]},
                "menu": {"AXChildren": ["paste"]}, "paste": {"AXTitle": "Paste", "AXEnabled": enabled}}
        did = []
        return types.SimpleNamespace(app=lambda pid: "app", get=lambda e, n: tree[e].get(n), press=lambda e: did.append(e) or 0, key=lambda *a: did.append("escape")), did

    def test_picks_the_item_after_opening_the_menu(self):
        api, did = self.api(True)
        with mock.patch.object(mac_keys.time, "sleep", lambda s: None):
            self.assertEqual("", mac_keys.chosen(api, 1, "Paste"))
        self.assertEqual(["edit", "paste"], did)

    def test_tells_a_greyed_out_or_missing_item_and_closes_the_menu(self):
        api, did = self.api(False)
        with mock.patch.object(mac_keys.time, "sleep", lambda s: None):
            self.assertEqual("Paste is greyed out", mac_keys.chosen(api, 1, "Paste"))
            self.assertEqual("Select All is missing", mac_keys.chosen(api, 1, "Select All"))
        self.assertEqual(["edit", "escape", "escape", "edit", "escape", "escape"], did)


if __name__ == "__main__":
    unittest.main()
