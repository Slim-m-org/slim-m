# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""An attachment the server made smaller is backed up, drilled and restored under its own name.

The original its row no longer names is never asked for, and a snapshot from before still finds it
in the mirror until that snapshot is pruned.
"""
import contextlib
import hashlib
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import backup_fixtures as fixtures  # noqa: E402
import backup_lib  # noqa: E402
import restore_drill_lib  # noqa: E402
import restore_lib  # noqa: E402
from test_restore_lib import quiet  # noqa: E402

SENT = b"a photo as it was sent, with many bytes"
SMALL = b"the smaller one"


class SmallerFileBackupTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.database, self.media = root / "live" / "slimm.db", root / "live" / "media"
        self.backup_root, self.data_dir = root / "backup", root / "restored"
        self.sha = fixtures.sha256_of(SENT)
        self.name = self.sha.hex()
        fixtures.build_database(self.database, attachments=[(self.sha, len(SENT), "image/png")])
        self.attachments = self.media / "attachments"
        self.attachments.mkdir(parents=True)
        (self.media / "avatars").mkdir()
        (self.attachments / self.name).write_bytes(SENT)

    def _make_smaller(self, name=None):
        """As the server does: the smaller file, then the row, then the original goes."""
        (self.attachments / (name or f"{self.name}.small")).write_bytes(SMALL)
        with contextlib.closing(sqlite3.connect(str(self.database))) as conn, conn:
            conn.execute("UPDATE attachments SET full_size = size, size = ?, small_sha256 = ?",
                         (len(SMALL), fixtures.sha256_of(SMALL)))
        (self.attachments / self.name).unlink()

    def _back_up(self, *more):
        return quiet(backup_lib.run, backup_lib.parse_args([
            "--database-path", str(self.database), "--media-dir", str(self.media),
            "--backup-root", str(self.backup_root), *more]))

    def _drill(self):
        return quiet(restore_drill_lib.run,
                     restore_drill_lib.parse_args(["--backup-root", str(self.backup_root)]))

    def test_the_smaller_file_is_mirrored_drilled_and_restored(self):
        self._make_smaller()
        code, out = self._back_up()
        self.assertEqual(code, 0, out)
        code, out = self._drill()
        self.assertEqual(code, 0, out)
        code, out = quiet(restore_lib.run, restore_lib.parse_args([
            "--backup-root", str(self.backup_root), "--data-dir", str(self.data_dir)]))
        self.assertEqual(code, 0, out)
        restored = self.data_dir / "media" / "attachments"
        self.assertEqual({path.name: path.read_bytes() for path in restored.iterdir()},
                         {f"{self.name}.small": SMALL})

    def test_a_backup_from_before_keeps_the_original_until_it_is_pruned(self):
        self._back_up()
        self._make_smaller()
        code, out = self._back_up()
        self.assertEqual(code, 0, out)
        mirror = self.backup_root / "attachments"
        self.assertEqual((mirror / self.name).read_bytes(), SENT)
        self.assertEqual((mirror / f"{self.name}.small").read_bytes(), SMALL)

    def test_the_drill_catches_a_smaller_file_that_is_cut_damaged_or_gone(self):
        self._make_smaller()
        self._back_up()
        mirrored = self.backup_root / "attachments" / f"{self.name}.small"
        for damaged in (SMALL[:4], SMALL[::-1]):
            mirrored.write_bytes(damaged)
            self.assertNotEqual(self._drill()[0], 0)
        mirrored.unlink()
        self.assertNotEqual(self._drill()[0], 0)

    def test_a_sealed_smaller_file_is_found_by_its_recorded_name(self):
        name = hashlib.sha256(b"stands in for the name").hexdigest() + ".small"
        self._make_smaller(name)
        ciphertext = fixtures.sealed_bytes("smaller")
        (self.attachments / name).write_bytes(ciphertext)
        with contextlib.closing(sqlite3.connect(str(self.database))) as conn, conn:
            conn.execute("INSERT INTO sealed_blobs (sha256, suffix, stored_name, stored_size, stored_sha256) "
                         "VALUES (?, '.small', ?, ?, ?)",
                         (self.sha, name, len(ciphertext), hashlib.sha256(ciphertext).digest()))
        code, out = self._back_up()
        self.assertEqual(code, 0, out)
        self.assertEqual((self.backup_root / "attachments" / name).read_bytes(), ciphertext)
        self.assertEqual(self._drill()[0], 0)


if __name__ == "__main__":
    unittest.main()
