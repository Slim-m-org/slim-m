# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The founder's first question: a tap on a page that has only just come up can be lost."""
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(HERE), str(HERE / "friend")]

import iphone_story


class Founder(unittest.TestCase):
    def test_the_page_is_read_before_it_is_tapped_and_has_to_go(self):
        friend = mock.Mock()
        friend.find_any.return_value = "Do this later"
        iphone_story.account(friend, "pass", founder=True)
        steps = friend.mock_calls
        tap = steps.index(mock.call.tap(name="Do this later", role="button", still=1.5))
        self.assertEqual(steps[tap + 1], mock.call.gone(name="Do this later", role="button", timeout=30))


if __name__ == "__main__":
    unittest.main()
