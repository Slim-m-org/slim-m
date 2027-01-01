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


class Stuck(unittest.TestCase):
    def test_a_start_that_hangs_tells_who_signed_and_who_asked(self):
        friend = mock.Mock()
        friend.ask.return_value = {"asked": [{"from": "SecurityAgent"}], "windows": [
            {"owner": "SecurityAgent", "layer": 8, "w": 400, "h": 200}, {"owner": "slim-m", "layer": 0, "w": 360, "h": 260}]}
        with mock.patch.object(mac_story, "signer", side_effect=["A1", "not set"]):
            told = mac_story.stuck(friend, "no window", Path("old"), Path("new"))
        self.assertIn("no window; signed by: before A1, after not set; other windows: ['SecurityAgent']", told)
        self.assertIn("SecurityAgent'}]", told)
        friend.look.assert_called_once_with("update-stuck")

    def test_the_signer_is_read_from_what_codesign_says(self):
        run = mock.Mock(return_value=mock.Mock(stderr="Identifier=x\nTeamIdentifier=not set\n"))
        self.assertEqual(mac_story.signer("app", run), "not set")


if __name__ == "__main__":
    unittest.main()
