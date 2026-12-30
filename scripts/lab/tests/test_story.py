# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What the Mac's story does when the app under test does not even stay open."""
import contextlib
import io
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import mac_story  # noqa: E402
from slimlab.friend import FriendError  # noqa: E402
from slimlab.recorder import Recorder  # noqa: E402
from slimlab.story import Story, summary  # noqa: E402


class Person:
    """Stands in for a friend whose app stays only when `stays` is asked for."""

    starts, works = {}, False

    def __init__(self, *given):
        self.name = given[0]

    def ask(self, what, stays=False):
        if not (stays or self.works):
            raise FriendError(f"{self.name}: the app ended by itself 2.1 s after its start")
        return {"version": "1"}

    def look(self, why):
        raise FriendError("nothing to see")

    tree = look

    def end(self):
        pass


class AsItIs(unittest.TestCase):
    def begin(self, works):
        Person.works, Person.starts = works, {}
        with tempfile.TemporaryDirectory() as folder, contextlib.redirect_stdout(io.StringIO()) as self.said:
            recorder = Recorder(Path(folder) / "run", Path(folder) / "private")
            story = Story(recorder, 1)
            with mock.patch.object(mac_story, "Friend", Person), mock.patch.object(mac_story.mac_copy, "make", lambda app, to: to):
                app = mac_story.as_it_is(story, recorder, types.SimpleNamespace(built=Path("/built")))
            summary([story.steps], {}, "macos")
            recorder.close()
        return str(app), [s["ok"] for s in story.steps]

    def test_an_app_that_stays_is_used_untouched(self):
        self.assertEqual(("/built/slimm_app.app", [True]), self.begin(True))
        self.assertEqual({}, Person.starts)

    def test_else_the_story_goes_on_with_the_crutch_and_the_table_says_so(self):
        self.assertEqual(("/built/observed/slimm_app.app", [False, True, False, True]), self.begin(False))
        self.assertEqual({"stays": True}, Person.starts)
        self.assertIn("| + | the app starts and stays, as it is | no |", self.said.getvalue())


if __name__ == "__main__":
    unittest.main()
