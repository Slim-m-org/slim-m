# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Going back with the copy the server made before an update, with and without a backup."""
import shutil
import sqlite3
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))

import backup_fixtures as fixtures  # noqa: E402
import restore_lib  # noqa: E402
from test_restore_lib import RestoreTestCase, quiet  # noqa: E402


class RestorePreUpdateCopyTest(RestoreTestCase):
    def setUp(self):
        super().setUp()
        self._back_up()
        shutil.copytree(self.live, self.data_dir)
        self.upgraded_to = fixtures.latest_migration() + 1
        self.folder = self.data_dir / "pre-update"
        self.folder.mkdir()
        self.copy = self.folder / "slimm-step0001-for9-29991231T030000Z.db"
        shutil.copyfile(self.data_dir / "slimm.db", self.copy)
        self._upgrade(self.data_dir / "slimm.db")

    def _upgrade(self, database):
        conn = sqlite3.connect(str(database))
        with conn:
            conn.execute(
                "INSERT INTO _sqlx_migrations (version, description, success, checksum, execution_time) "
                "VALUES (?, 'the upgrade', 1, x'00', 0)", (self.upgraded_to,))
        conn.close()

    def _version(self):
        conn = sqlite3.connect(str(self.data_dir / "slimm.db"))
        try:
            return conn.execute("SELECT max(version) FROM _sqlx_migrations").fetchone()[0]
        finally:
            conn.close()

    def test_before_migration_takes_the_copy_and_leaves_the_files_alone(self):
        code, output = self._restore("--before-migration", str(self.upgraded_to), "--force")

        self.assertEqual(code, 0, output)
        self.assertEqual(self._version(), self.upgraded_to - 1)
        self.assertIn("made before an update", output)
        self.assertEqual((self.data_dir / "media" / "avatars" / "space-icon").read_bytes(), b"icon")
        self.assertEqual(len(list(self.data_dir.glob("slimm.db.before-restore-*"))), 1)
        self.assertTrue(self.copy.is_file())

    def test_the_copy_is_on_the_disk_before_it_says_so(self):
        with mock.patch.object(restore_lib.os, "sync") as sync:
            code, output = self._restore("--before-migration", str(self.upgraded_to), "--force")

        self.assertEqual(code, 0, output)
        sync.assert_called_once_with()

    def test_no_backup_at_all_is_needed(self):
        args = restore_lib.parse_args(
            ["--data-dir", str(self.data_dir), "--before-migration", str(self.upgraded_to), "--force"])

        code, output = quiet(restore_lib.run, args)

        self.assertEqual(code, 0, output)
        self.assertEqual(self._version(), self.upgraded_to - 1)

    def test_the_database_keeps_its_mode_and_not_that_of_the_private_copy(self):
        self.copy.chmod(0o600)
        (self.data_dir / "slimm.db").chmod(0o644)

        code, output = self._restore("--before-migration", str(self.upgraded_to), "--force")

        self.assertEqual(code, 0, output)
        self.assertEqual((self.data_dir / "slimm.db").stat().st_mode & 0o777, 0o644)

    def test_it_still_refuses_to_replace_a_database_without_force(self):
        code, output = self._restore("--before-migration", str(self.upgraded_to))

        self.assertEqual(code, 1, output)
        self.assertEqual(self._version(), self.upgraded_to)

    def test_a_backup_from_after_the_copy_and_before_the_update_wins(self):
        self.copy.rename(self.folder / "slimm-step0001-for9-20000101T000000Z.db")

        code, output = self._restore("--before-migration", str(self.upgraded_to), "--force")

        self.assertEqual(code, 0, output)
        self.assertNotIn("made before an update", output)

    def test_a_newer_encrypted_backup_it_cannot_look_into_is_named(self):
        self.copy.rename(self.folder / "slimm-step0001-for9-20000101T000000Z.db")
        for snapshot in (self.backup_root / "db").glob("slimm-*.db"):
            snapshot.rename(f"{snapshot}.age")

        code, output = self._restore("--before-migration", str(self.upgraded_to), "--force")

        self.assertEqual(code, 0, output)
        self.assertIn("1 encrypted backup(s) are newer", output)

    def test_a_damaged_copy_is_not_put_in_place(self):
        self.copy.write_bytes(b"not a database")

        code, output = self._restore("--db-snapshot", str(self.copy), "--force")

        self.assertEqual(code, 1, output)
        self.assertEqual(self._version(), self.upgraded_to)

    def test_an_unfinished_copy_is_never_chosen(self):
        shutil.rmtree(self.backup_root)
        self.copy.rename(Path(f"{self.copy}.partial"))

        code, output = self._restore("--before-migration", str(self.upgraded_to), "--force")

        self.assertEqual(code, 1, output)
        self.assertEqual(self._version(), self.upgraded_to)


if __name__ == "__main__":
    unittest.main()
