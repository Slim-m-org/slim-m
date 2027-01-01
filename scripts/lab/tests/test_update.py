# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Step 16 must look for the old app's message where messages show."""
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(HERE), str(HERE / "friend")]

import mac_story
from slimlab.friend import FriendError


class Reached(Exception):
    pass


class Update(unittest.TestCase):
    def test_the_friend_left_on_the_call_goes_to_the_channel_first(self):
        host = mock.Mock(phone=False)
        host.visible.return_value = [{"name": "Leave call"}, {"name": "general, unread"}]
        story = mock.Mock(friends=[host], seed=1)
        # Ends the step where the old app would start: what matters is what the host did before.
        with mock.patch.object(mac_story, "Friend"), mock.patch.object(mac_story, "shutil"), mock.patch.object(mac_story, "short_computer_name", side_effect=Reached), \
                self.assertRaises(Reached):
            mac_story.update(story, mock.Mock(private=Path("/nowhere")), mock.Mock(), Path("/nowhere"), {})
        host.tap.assert_called_once_with(name="general", role="button")
        host.find.assert_called_once_with(name="Message #general", role="field")


if __name__ == "__main__":
    unittest.main()
