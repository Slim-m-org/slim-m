# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import unittest

import e2e_voice_roster_live as live


class Client:
    def __init__(self, label, x=40):
        self.label, self.x = label, x

    def nodes(self):
        return [{"t": live.RAIL_HANDLE, "x": 300, "y": 10},
                {"t": f"{live.L.VOICE_CHANNEL}, voice channel", "x": 40, "y": 100},
                {"t": self.label, "x": self.x, "y": 130}]


class RailRow(unittest.TestCase):
    def test_a_row_is_found_with_the_words_the_app_adds_after_the_name(self):
        for label in ("Bob\nBob", "Bob, microphone off", "Bob, speaking, deafened"):
            self.assertTrue(live._named(Client(label), "Bob", rail=True), label)

    def test_a_longer_name_or_a_tile_beside_the_rail_is_not_the_row(self):
        self.assertFalse(live._named(Client("Bobby, microphone off"), "Bob", rail=True))
        self.assertFalse(live._named(Client("Bob, muted", x=600), "Bob", rail=True))


if __name__ == "__main__":
    unittest.main()
