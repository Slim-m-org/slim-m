# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Unit coverage for the call dock helpers in e2e_voice_ui."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import e2e_labels as L  # noqa: E402
import e2e_voice_ui  # noqa: E402


class _Clicks:
    def __init__(self):
        self.clicked = []

    def click(self, label, **kwargs):
        self.clicked.append(label)


class DockMoreTest(unittest.TestCase):
    def test_opening_the_canvas_picks_it_from_the_more_menu(self):
        client = _Clicks()
        e2e_voice_ui.open_canvas(client)
        self.assertEqual(client.clicked, [L.DOCK_MORE, L.OPEN_CANVAS])

    def test_closing_the_canvas_picks_it_from_the_more_menu(self):
        client = _Clicks()
        e2e_voice_ui.close_canvas(client)
        self.assertEqual(client.clicked, [L.DOCK_MORE, L.CLOSE_CANVAS])


if __name__ == "__main__":
    unittest.main()
