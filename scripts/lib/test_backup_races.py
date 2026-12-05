# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A file the live server changes while a backup runs never leaves a snapshot that fails its drill.

The snapshot is taken first and the files are copied after it. A picture replaced, or a file
deleted, or deleted and uploaded again under a new salt, in between left a snapshot naming
bytes the live volume no longer had: the drill failed, restore.py refused the whole snapshot,
and the warning blamed orphaned rows (E9, E13).
"""
import sys
import tempfile
import unittest
import uuid
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))

import backup_fixtures as fixtures  # noqa: E402
import backup_lib  # noqa: E402
from backup_deployment import Deployment  # noqa: E402

USER = fixtures.new_user_id()
AVATAR = str(uuid.UUID(bytes=USER))
PLAIN = b"the bytes a member uploaded"
SHA = fixtures.sha256_of(PLAIN)
REAL_VACUUM = backup_lib.vacuum_into


class RaceCase(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.live = Deployment(self.root, attachments=[(SHA, len(PLAIN), "image/png")],
                               avatar_users=[(USER, "someone")])
        self.avatar = fixtures.sealed_bytes("avatar", 300)
        self.live.profile_file(AVATAR, f"{AVATAR}.sealed", self.avatar)
        self.sealed = fixtures.sealed_bytes("first salt", 200)
        self.name = self.live.seal(SHA, "", "attachment", self.sealed)

    def back_up_while(self, change, times=1):
        """Backs up with `change` run on the live deployment right after each of the first `times` snapshots."""
        calls = []

        def vacuum_then_change(source, dest):
            REAL_VACUUM(source, dest)
            calls.append(dest)
            if len(calls) <= times:
                change(len(calls))

        with mock.patch.object(backup_lib, "vacuum_into", vacuum_then_change):
            return self.live.back_up()

    def assert_consistent(self, result):
        code, out, snapshot = result
        self.assertEqual(code, 0, out)
        self.assertEqual(self.live.drill(snapshot)[0], 0)
        data_dir = self.root / f"restored-{snapshot.stem}"
        self.assertEqual(self.live.restore(snapshot, data_dir)[0], 0)
        return data_dir


class RaceTest(RaceCase):
    def test_a_picture_replaced_after_the_snapshot_is_backed_up_as_replaced(self):
        newer = fixtures.sealed_bytes("a newer avatar", 400)

        data_dir = self.assert_consistent(self.back_up_while(
            lambda _: self.live.profile_file(AVATAR, f"{AVATAR}.sealed", newer)))

        self.assertEqual((data_dir / "media" / "avatars" / f"{AVATAR}.sealed").read_bytes(), newer)

    def test_a_file_deleted_after_the_snapshot_is_not_an_orphaned_row(self):
        def delete(_):
            self.live.execute("DELETE FROM sealed_blobs")
            self.live.execute("DELETE FROM attachments")
            (self.live.media / "attachments" / self.name).unlink()

        code, out, snapshot = self.back_up_while(delete)

        self.assertNotIn("orphaned", out)
        self.assert_consistent((code, out, snapshot))

    def test_a_file_deleted_and_uploaded_again_under_a_new_salt_is_backed_up_as_uploaded(self):
        again = fixtures.sealed_bytes("second salt", 200)

        data_dir = self.assert_consistent(self.back_up_while(
            lambda _: self.live.seal(SHA, "", "attachment", again)))

        self.assertEqual((data_dir / "media" / "attachments" / self.name).read_bytes(), again)

    def test_a_file_that_keeps_changing_is_named_as_changed_during_the_backup(self):
        def replace(call):
            self.live.profile_file(AVATAR, f"{AVATAR}.sealed",
                                   fixtures.sealed_bytes(f"avatar {call}", 300 + call))

        code, out, _ = self.back_up_while(replace, times=10)

        self.assertEqual(code, 3, out)
        self.assertIn(f"CHANGED DURING THE BACKUP  avatars/{AVATAR}.sealed", out)
        self.assertIn("changed while the backup ran", out)
        self.assertNotIn("orphaned", out)

    def test_a_real_orphan_is_still_reported_after_a_second_look(self):
        (self.live.media / "attachments" / self.name).unlink()

        code, out, _ = self.back_up_while(lambda _: None)

        self.assertEqual(code, 3, out)
        self.assertIn("orphaned database rows", out)


if __name__ == "__main__":
    unittest.main()
