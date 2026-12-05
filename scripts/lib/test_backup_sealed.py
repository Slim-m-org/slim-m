# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A backup taken while the server is sealing blobs restores with no gaps; only the restore needs the key.

The database is caught mid-sweep: one attachment sealed with its plain copy gone, one sealed
with its plain copy still there, one not reached yet, a sealed kept original and a sealed
avatar. The backup, the drill and a full restore all run without --allow-missing-files,
copying and checking ciphertext by the name, size and digest the server recorded in
sealed_blobs; the backup and the drill never need the key.
"""
import hashlib
import sqlite3
import sys
import tempfile
import unittest
import uuid
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import backup_fixtures as fixtures  # noqa: E402
import backup_lib  # noqa: E402
import restore_drill_lib  # noqa: E402
import restore_lib  # noqa: E402
from test_restore_lib import quiet  # noqa: E402


def _stored_name(label, suffix=""):
    """Stands in for the server's HMAC name; the scripts never compute it."""
    return hashlib.sha256(label.encode()).hexdigest() + suffix


class SealedBackupTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.database = root / "live" / "slimm.db"
        self.media = root / "live" / "media"
        self.backup_root = root / "backup"
        self.data_dir = root / "restored"
        self.user = fixtures.new_user_id()
        self.files = {}
        self._build()

    def _content(self, label):
        plain = f"plain bytes of {label}".encode()
        return fixtures.sha256_of(plain), plain

    def _seal(self, conn, sha, suffix, label):
        name = _stored_name(label, suffix)
        ciphertext = fixtures.sealed_bytes(label)
        (self.media / "attachments" / name).write_bytes(ciphertext)
        conn.execute(
            "INSERT INTO sealed_blobs (sha256, suffix, stored_name, stored_size, stored_sha256) "
            "VALUES (?, ?, ?, ?, ?)",
            (sha, suffix, name, len(ciphertext), hashlib.sha256(ciphertext).digest()),
        )
        self.files[f"attachments/{name}"] = ciphertext

    def _build(self):
        sealed_sha, sealed_plain = self._content("sealed")
        both_sha, both_plain = self._content("sealed, plain copy not yet removed")
        plain_sha, plain_plain = self._content("not reached by the sweep")
        fixtures.build_database(
            self.database,
            attachments=[(sha, len(data), "image/png") for sha, data in (
                (sealed_sha, sealed_plain), (both_sha, both_plain), (plain_sha, plain_plain))],
            avatar_users=[(self.user, "someone")],
        )
        (self.media / "attachments").mkdir(parents=True)
        fixtures.write_attachment_file(self.media, both_sha, both_plain)
        fixtures.write_attachment_file(self.media, plain_sha, plain_plain)
        self.files[f"attachments/{plain_sha.hex()}"] = plain_plain
        conn = sqlite3.connect(str(self.database))
        conn.execute("UPDATE attachments SET original_size = 99 WHERE sha256 = ?", (sealed_sha,))
        self._seal(conn, sealed_sha, "", "sealed")
        self._seal(conn, sealed_sha, ".orig", "sealed original")
        self._seal(conn, both_sha, "", "both")
        conn.commit()
        conn.close()
        avatars = self.media / "avatars"
        avatars.mkdir(parents=True)
        avatar = f"{uuid.UUID(bytes=self.user)}.sealed"
        self.avatar_bytes = fixtures.sealed_bytes("avatar")
        (avatars / avatar).write_bytes(self.avatar_bytes)
        self.files[f"avatars/{avatar}"] = self.avatar_bytes

    def _back_up(self):
        code, out = quiet(backup_lib.run, backup_lib.parse_args([
            "--database-path", str(self.database), "--media-dir", str(self.media),
            "--backup-root", str(self.backup_root),
        ]))
        self.assertEqual(code, 0, out)

    def _restore(self):
        """Sealed blobs make the restore check a key (D3); the check here always passes."""
        key = self.data_dir.parent / "data-key"
        key.write_text("a key the scripts never open")
        return quiet(restore_lib.run, restore_lib.parse_args([
            "--backup-root", str(self.backup_root), "--data-dir", str(self.data_dir),
            "--data-key-file", str(key), "--check-data-key-with", "true"]))

    def test_backup_and_drill_carry_every_sealed_blob_without_the_key_and_restore_it(self):
        self._back_up()
        for label, data in self.files.items():
            self.assertEqual((self.backup_root / label).read_bytes(), data, label)

        code, out = quiet(restore_drill_lib.run,
                          restore_drill_lib.parse_args(["--backup-root", str(self.backup_root)]))
        self.assertEqual(code, 0, out)

        code, out = self._restore()
        self.assertEqual(code, 0, out)
        for label, data in self.files.items():
            self.assertEqual((self.data_dir / "media" / label).read_bytes(), data, label)

    def test_the_drill_catches_a_sealed_blob_that_does_not_match_its_digest(self):
        self._back_up()
        damaged = next(label for label in self.files if label.startswith("attachments/")
                       and label != f"attachments/{self._content('not reached by the sweep')[0].hex()}")
        path = self.backup_root / damaged
        path.write_bytes(bytes(len(path.read_bytes())))

        code, _ = quiet(restore_drill_lib.run,
                        restore_drill_lib.parse_args(["--backup-root", str(self.backup_root)]))
        self.assertNotEqual(code, 0)

    def test_a_stored_name_that_could_leave_the_directory_is_refused(self):
        conn = sqlite3.connect(str(self.database))
        conn.execute("PRAGMA ignore_check_constraints = ON")
        conn.execute("UPDATE sealed_blobs SET stored_name = '../../etc/passwd' WHERE suffix = ''"
                     " AND stored_name = ?", (_stored_name("both"),))
        conn.commit()
        conn.close()
        code, out = quiet(backup_lib.run, backup_lib.parse_args([
            "--database-path", str(self.database), "--media-dir", str(self.media),
            "--backup-root", str(self.backup_root),
        ]))
        self.assertIn("sealed_blobs.stored_name is not a stored name", out)
        self.assertFalse(Path(self.backup_root, "etc").exists())

    def _run_backup(self):
        return quiet(backup_lib.run, backup_lib.parse_args([
            "--database-path", str(self.database), "--media-dir", str(self.media),
            "--backup-root", str(self.backup_root),
        ]))

    def _sealed_attachment(self):
        return self.media / "attachments" / _stored_name("sealed")

    def test_a_damaged_sealed_avatar_never_replaces_the_good_mirror_copy(self):
        self._back_up()
        source = next((self.media / "avatars").glob("*.sealed"))
        source.write_bytes(b"rotted")

        code, out = self._run_backup()

        self.assertEqual(code, 3, out)
        self.assertIn("SOURCE DAMAGED, MIRROR KEPT", out)
        self.assertEqual((self.backup_root / "avatars" / source.name).read_bytes(), self.avatar_bytes)

    def test_a_damaged_sealed_attachment_the_ledger_agrees_with_keeps_the_mirror_copy(self):
        self._back_up()
        good = (self.backup_root / "attachments" / _stored_name("sealed")).read_bytes()
        rotted = b"SLMBLOB\x01" + bytes(5)
        self._sealed_attachment().write_bytes(rotted)
        conn = sqlite3.connect(str(self.database))
        conn.execute("UPDATE sealed_blobs SET stored_size = ?, stored_sha256 = ? WHERE stored_name = ?",
                     (len(rotted), hashlib.sha256(rotted).digest(), _stored_name("sealed")))
        conn.commit()
        conn.close()

        code, out = self._run_backup()

        self.assertEqual(code, 3, out)
        self.assertIn("SOURCE DAMAGED, MIRROR KEPT", out)
        self.assertEqual((self.backup_root / "attachments" / _stored_name("sealed")).read_bytes(), good)

    def test_a_live_file_that_does_not_match_its_snapshot_is_reported_and_not_mirrored(self):
        rewritten = fixtures.sealed_bytes("rewritten after the snapshot", 50)
        self._sealed_attachment().write_bytes(rewritten)

        code, out = self._run_backup()

        self.assertEqual(code, 3, out)
        self.assertIn("LIVE FILE DOES NOT MATCH THE SNAPSHOT", out)
        self.assertFalse((self.backup_root / "attachments" / _stored_name("sealed")).exists())

    def test_the_drill_fails_a_mirrored_avatar_that_is_not_a_sealed_blob(self):
        self._back_up()
        mirrored = next((self.backup_root / "avatars").glob("*.sealed"))
        mirrored.write_bytes(b"x" * 90)

        code, out = quiet(restore_drill_lib.run,
                          restore_drill_lib.parse_args(["--backup-root", str(self.backup_root)]))

        self.assertNotEqual(code, 0)
        self.assertIn("sealed blob header", out)

    def _set_aside(self):
        """A row the current key did not seal, with its old-key ciphertext still on disk."""
        sha = self._content("sealed")[0]
        name = _stored_name("old key", "")
        old = fixtures.sealed_bytes("old key")
        (self.media / "attachments" / name).write_bytes(old)
        conn = sqlite3.connect(str(self.database))
        conn.execute(
            "INSERT INTO lost_sealed_blobs (stored_name, sha256, suffix, stored_size, stored_sha256, lost_at)"
            " VALUES (?, ?, '', ?, ?, 1)", (name, sha, len(old), hashlib.sha256(old).digest()))
        conn.commit()
        conn.close()
        return name, old

    def test_ciphertext_set_aside_by_a_key_change_is_mirrored_drilled_and_restored(self):
        name, old = self._set_aside()
        self._back_up()
        self.assertEqual((self.backup_root / "attachments" / name).read_bytes(), old)

        code, out = quiet(restore_drill_lib.run,
                          restore_drill_lib.parse_args(["--backup-root", str(self.backup_root)]))
        self.assertEqual(code, 0, out)
        code, out = self._restore()
        self.assertEqual(code, 0, out)
        self.assertEqual((self.data_dir / "media" / "attachments" / name).read_bytes(), old)

    def test_the_drill_fails_set_aside_ciphertext_that_does_not_match_its_digest(self):
        name, old = self._set_aside()
        self._back_up()
        (self.backup_root / "attachments" / name).write_bytes(bytes(len(old)))

        code, _ = quiet(restore_drill_lib.run,
                        restore_drill_lib.parse_args(["--backup-root", str(self.backup_root)]))
        self.assertNotEqual(code, 0)

    def test_the_sealed_shape_follows_the_chunk_size_formula(self):
        import sealed_format
        for plain in (0, 1, 65536, 65537, 200000):
            chunks = max(1, -(-plain // 65536))
            self.assertTrue(sealed_format.size_is_possible(40 + plain + 16 * chunks), plain)
        self.assertFalse(sealed_format.size_is_possible(39))
        self.assertFalse(sealed_format.size_is_possible(40))
        self.assertFalse(sealed_format.size_is_possible(40 + 65536 + 16 + 16))
        self.assertFalse(sealed_format.size_is_possible(40 + 65536 + 16 + 5))


if __name__ == "__main__":
    unittest.main()
