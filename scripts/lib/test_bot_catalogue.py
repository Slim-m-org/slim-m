# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The list of slim-m's own bots becomes the app's asset, or is refused with every reason at once."""
import copy
import json
import unittest

import bot_catalogue

GREETER = {
    "id": "greeter",
    "name": "Greeter",
    "summary": "Welcomes new members in a channel you pick.",
    "permissions": ["VIEW_CHANNEL", "SEND_MESSAGES"],
    "settings": [
        {"name": "GREETER_KEY", "label": "Key", "required": True, "secret": True, "example": "abc"},
        {"name": "GREETER_MESSAGE", "label": "Text", "required": False, "secret": False, "example": "Hi"},
        {"name": "SLIMM_CHANNELS", "label": "Channel", "required": True, "secret": False, "example": ""},
        {"name": "BEST_CHANNEL", "label": "Best", "required": True, "kind": "channel"},
    ],
    "next": "Type !welcome here in the channel.",
}


def listed(**changes):
    bot = copy.deepcopy(GREETER)
    bot.update(changes)
    return {"version": "0.32", "bots": [bot]}


class Conversion(unittest.TestCase):
    def test_permission_names_become_the_servers_own_bits(self):
        bits = bot_catalogue.permission_bits()
        self.assertEqual((bits["VIEW_CHANNEL"], bits["SEND_MESSAGES"], bits["READ_DEBUG_LOGS"]), (2, 4, 1 << 23))
        self.assertNotIn("ALL", bits)
        self.assertEqual(bot_catalogue.for_app(listed())["bots"][0]["permissions"], 6)

    def test_only_what_a_bot_cannot_start_without_is_asked_for(self):
        settings = bot_catalogue.for_app(listed())["bots"][0]["settings"]
        self.assertEqual(settings, [
            {"name": "GREETER_KEY", "label": "Key", "example": "abc", "secret": True},
            {"name": "SLIMM_CHANNELS", "label": "Channel", "channel": True},
            {"name": "BEST_CHANNEL", "label": "Best", "channel": True},
        ])

    def test_an_address_says_whether_it_may_be_plain_http(self):
        def address(name):
            return {"name": name, "label": "Address", "required": True}
        given = [address("A_URL"), address("B_URL"), {"name": "B_ALLOW_HTTP", "label": "1 for http", "required": False}]
        self.assertEqual(bot_catalogue.for_app(listed(settings=given))["bots"][0]["settings"], [
            {"name": "A_URL", "label": "Address", "address": True},
            {"name": "B_URL", "label": "Address", "address": True, "allow_http": "B_ALLOW_HTTP"},
        ])

    def test_a_sample_says_that_it_is_one(self):
        self.assertNotIn("sample", bot_catalogue.for_app(listed()))
        self.assertIs(bot_catalogue.for_app(listed(), sample=True)["sample"], True)

    def test_what_the_app_cannot_show_or_the_file_cannot_hold_is_refused(self):
        wrong = {
            "id": "Greeter Bot",
            "summary": "One two three four five six seven eight nine ten eleven twelve thirteen.",
            "permissions": ["VIEW_CHANNEL", "FLY"],
            "settings": [{"name": "bad name", "label": "x", "required": True},
                         {"name": "SLIMM_URL", "label": "x", "required": True}],
            "next": "Two\nlines",
        }
        for field, value in wrong.items():
            with self.subTest(field), self.assertRaises(ValueError) as refused:
                bot_catalogue.for_app(listed(**{field: value}))
            self.assertIn(field if field != "settings" else "bad name", str(refused.exception))
        with self.assertRaises(ValueError) as refused:
            bot_catalogue.for_app(listed(**wrong))
        self.assertGreaterEqual(len(str(refused.exception).splitlines()), 6)

    def test_a_missing_part_and_a_bot_listed_twice_are_refused(self):
        twice = listed()
        twice["bots"] *= 2
        without = listed()
        del without["bots"][0]["next"]
        for source in (twice, without, {"version": "latest", "bots": []}):
            with self.assertRaises(ValueError):
                bot_catalogue.for_app(source)


class TheAppsOwn(unittest.TestCase):
    def test_the_asset_is_what_the_script_would_write(self):
        text = bot_catalogue.ASSET.read_text(encoding="utf-8")
        asset = json.loads(text)
        self.assertEqual(bot_catalogue.problems(asset), [])
        self.assertEqual(bot_catalogue.written(asset), text)


if __name__ == "__main__":
    unittest.main()
