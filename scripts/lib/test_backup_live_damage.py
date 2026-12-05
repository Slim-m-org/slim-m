# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Damage to a live file the mirror already holds is reported, and never replaces the good copy.

An incremental backup used to count a file the mirror already held as present without reading
the live copy, so a flipped, cut or deleted live file went unreported (E3, E12). A picture with
no profile_files row was copied over the mirror on every run, checked by shape only, so a
flipped byte replaced the last good copy with no report (E4, E11).
"""
import sys
import tempfile
import unittest
import uuid
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import backup_fixtures as fixtures  # noqa: E402
from backup_deployment import Deployment  # noqa: E402

USER = fixtures.new_user_id()
AVATAR = str(uuid.UUID(bytes=USER))
PLAIN = b"the bytes a member uploaded"
SHA = fixtures.sha256_of(PLAIN)


def _flipped(data, at):
    changed = bytearray(data)
    changed[at] ^= 1
    return bytes(changed)


class LiveDamageCase(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.live = Deployment(self.root, attachments=[(SHA, len(PLAIN), "image/png")],
                               avatar_users=[(USER, "someone")])

    def source(self, directory, name):
        return self.live.media / directory / name

    def mirror(self, directory, name):
        return self.live.backup_root / directory / name

    def assert_reported_and_kept(self, directory, name, good, out):
        self.assertIn(f"SOURCE DAMAGED, MIRROR KEPT  {directory}/{name}", out)
        self.assertEqual(self.mirror(directory, name).read_bytes(), good)


class RecordedFileTest(LiveDamageCase):
    """E3, E12: a file with a recorded digest the mirror already holds."""

    def setUp(self):
        super().setUp()
        self.avatar = fixtures.sealed_bytes("avatar", 300)
        self.live.profile_file(AVATAR, f"{AVATAR}.sealed", self.avatar)
        self.sealed = fixtures.sealed_bytes("attachment", 300)
        self.name = self.live.seal(SHA, "", "attachment", self.sealed)
        self.assertEqual(self.live.back_up()[0], 0)

    def test_a_flipped_live_picture_and_attachment_are_reported_and_the_mirror_kept(self):
        self.source("avatars", f"{AVATAR}.sealed").write_bytes(_flipped(self.avatar, 100))
        self.source("attachments", self.name).write_bytes(_flipped(self.sealed, 150))

        code, out, snapshot = self.live.back_up()

        self.assertEqual(code, 3, out)
        self.assert_reported_and_kept("avatars", f"{AVATAR}.sealed", self.avatar, out)
        self.assert_reported_and_kept("attachments", self.name, self.sealed, out)
        self.assertIn("mirror holds a good copy", out)
        self.assertEqual(self.live.drill(snapshot)[0], 0)

    def test_a_cut_or_unsealed_live_file_is_reported(self):
        self.source("avatars", f"{AVATAR}.sealed").write_bytes(self.avatar[:-30])
        self.source("attachments", self.name).write_bytes(b"\0" * len(self.sealed))

        code, out, _ = self.live.back_up()

        self.assertEqual(code, 3, out)
        self.assert_reported_and_kept("avatars", f"{AVATAR}.sealed", self.avatar, out)
        self.assert_reported_and_kept("attachments", self.name, self.sealed, out)

    def test_a_live_file_gone_while_its_row_stays_is_reported(self):
        self.source("attachments", self.name).unlink()

        code, out, snapshot = self.live.back_up()

        self.assertEqual(code, 3, out)
        self.assertIn(f"attachments/{self.name} is missing from the live volume", out)
        self.assertEqual(self.live.drill(snapshot)[0], 0)

    def test_an_untouched_live_volume_stays_quiet(self):
        code, out, _ = self.live.back_up()

        self.assertEqual(code, 0, out)
        self.assertNotIn("SOURCE DAMAGED", out)


class UnrecordedPictureTest(LiveDamageCase):
    """E4, E11: a picture written before profile_files, not yet recorded by the server's sweep."""

    def setUp(self):
        super().setUp()
        fixtures.write_attachment_file(self.live.media, SHA, PLAIN)
        self.avatar = fixtures.sealed_bytes("avatar from before the ledger", 300)
        self.source("avatars", f"{AVATAR}.sealed").write_bytes(self.avatar)
        _, _, self.older = self.live.back_up()

    def test_a_flipped_byte_never_replaces_the_good_mirror_copy(self):
        self.source("avatars", f"{AVATAR}.sealed").write_bytes(_flipped(self.avatar, 100))

        code, out, snapshot = self.live.back_up()

        self.assertEqual(code, 3, out)
        self.assert_reported_and_kept("avatars", f"{AVATAR}.sealed", self.avatar, out)
        self.assertIn("no recorded sha256", out)
        self.assertEqual(self.live.drill(snapshot)[0], 0)
        self.assertEqual(self.live.drill(self.older)[0], 0)

    def test_an_unchanged_picture_is_already_present(self):
        code, out, _ = self.live.back_up()

        self.assertEqual(code, 0, out)
        self.assertIn("avatars: 0 copied", out)

    def test_a_server_without_the_ledger_still_gets_a_changed_picture(self):
        self.live.execute("DROP TABLE profile_files")
        newer = fixtures.sealed_bytes("a newer avatar", 300)
        self.source("avatars", f"{AVATAR}.sealed").write_bytes(newer)

        code, out, _ = self.live.back_up()

        self.assertEqual(code, 0, out)
        self.assertEqual(self.mirror("avatars", f"{AVATAR}.sealed").read_bytes(), newer)


if __name__ == "__main__":
    unittest.main()
