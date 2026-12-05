# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Profile pictures are checked against the digest the server recorded, like attachments.

An avatar, a banner or the space icon is replaced in place under a fixed name, so a byte flip
or a cut inside a chunk kept the shape of a sealed blob: the backup copied it over the good
mirror copy and the drill still passed (D8).
"""
import sqlite3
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
BANNER = f"banner-{AVATAR}"


def _flipped(data, at):
    changed = bytearray(data)
    changed[at] ^= 1
    return bytes(changed)


class ProfileFilesTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.live = Deployment(self.root, avatar_users=[(USER, "someone")])
        self.live.execute("UPDATE users SET banner_updated_at = 1")
        self.live.execute("UPDATE space_settings SET icon_updated_at = 1")
        self.files = {
            f"{AVATAR}.sealed": fixtures.sealed_bytes("avatar", 200),
            "space-icon.sealed": fixtures.sealed_bytes("icon", 200),
            BANNER: b"a banner from before sealing was on",
        }
        for stored, data in self.files.items():
            self.live.profile_file(stored.removesuffix(".sealed"), stored, data)

    def _source(self, stored):
        return self.live.media / "avatars" / stored

    def _mirror(self, stored):
        return self.live.backup_root / "avatars" / stored

    def _damage_the_sources(self):
        """A flip in a sealed avatar, a cut inside the icon's last chunk, a flip in a plain banner."""
        self._source(f"{AVATAR}.sealed").write_bytes(_flipped(self.files[f"{AVATAR}.sealed"], 100))
        self._source("space-icon.sealed").write_bytes(self.files["space-icon.sealed"][:-30])
        self._source(BANNER).write_bytes(_flipped(self.files[BANNER], -1))

    def test_a_flipped_or_cut_source_is_reported_and_never_replaces_the_good_mirror_copy(self):
        self.assertEqual(self.live.back_up()[0], 0)
        self._damage_the_sources()

        code, out, snapshot = self.live.back_up()

        self.assertEqual(code, 3, out)
        for stored, data in self.files.items():
            self.assertIn(f"SOURCE DAMAGED, MIRROR KEPT  avatars/{stored}", out)
            self.assertEqual(self._mirror(stored).read_bytes(), data, stored)
        self.assertEqual(self.live.drill(snapshot)[0], 0)

    def test_a_damaged_source_with_no_good_mirror_copy_is_reported_and_not_mirrored(self):
        self._damage_the_sources()

        code, out, _ = self.live.back_up()

        self.assertEqual(code, 3, out)
        for stored in self.files:
            self.assertIn(f"DOES NOT MATCH THE SNAPSHOT  avatars/{stored}", out)
            self.assertFalse(self._mirror(stored).exists(), stored)

    def test_the_drill_fails_a_mirror_copy_that_does_not_match_its_digest(self):
        _, _, snapshot = self.live.back_up()
        for stored, data in self.files.items():
            with self.subTest(stored=stored):
                self._mirror(stored).write_bytes(_flipped(data, 20))
                code, out = self.live.drill(snapshot)
                self.assertEqual(code, 1, out)
                self.assertIn(stored, out)
                self._mirror(stored).write_bytes(data)

    def test_each_snapshot_restores_the_picture_it_recorded(self):
        _, _, older = self.live.back_up()
        newer_avatar = fixtures.sealed_bytes("a newer avatar", 300)
        self.live.profile_file(AVATAR, f"{AVATAR}.sealed", newer_avatar)
        _, _, newer = self.live.back_up()

        for snapshot, expected in ((older, self.files[f"{AVATAR}.sealed"]), (newer, newer_avatar)):
            data_dir = self.root / f"restored-{snapshot.stem}"
            code, out = self.live.restore(snapshot, data_dir)
            self.assertEqual(code, 0, out)
            self.assertEqual((data_dir / "media" / "avatars" / f"{AVATAR}.sealed").read_bytes(),
                             expected)

    def test_a_picture_sealed_since_the_last_backup_restores_in_the_form_each_snapshot_recorded(self):
        _, _, older = self.live.back_up()
        sealed = fixtures.sealed_bytes("the banner, sealed by the sweep", 100)
        self.live.profile_file(BANNER, f"{BANNER}.sealed", sealed)
        _, _, newer = self.live.back_up()

        for snapshot, stored, expected in ((older, BANNER, self.files[BANNER]),
                                           (newer, f"{BANNER}.sealed", sealed)):
            data_dir = self.root / f"restored-{snapshot.stem}"
            self.assertEqual(self.live.restore(snapshot, data_dir)[0], 0)
            self.assertEqual((data_dir / "media" / "avatars" / stored).read_bytes(), expected)

    def test_a_stored_name_for_another_picture_is_refused(self):
        conn = sqlite3.connect(str(self.live.database))
        conn.execute("PRAGMA ignore_check_constraints = ON")
        conn.execute("UPDATE profile_files SET stored_name = '../../escape' WHERE name = 'space-icon'")
        conn.commit()
        conn.close()

        code, out, _ = self.live.back_up()

        self.assertEqual(code, 3, out)
        self.assertIn("profile_files.stored_name", out)
        self.assertFalse((self.root / "escape").exists())


if __name__ == "__main__":
    unittest.main()
