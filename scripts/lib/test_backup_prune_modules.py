# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""With mirror pruning on, module data the server deleted leaves the backup too."""
import argparse
import contextlib
import gzip
import io
import json
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import backup_fixtures as fixtures  # noqa: E402
import backup_lib  # noqa: E402
import backup_prune_mirror  # noqa: E402
from test_backup_age import AgeBackupCase  # noqa: E402


def quiet(call, *args):
    with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
        return call(*args)


class PruneModuleDataTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.live_modules = self.root / "modules"
        self.live_modules.mkdir()
        conn = sqlite3.connect(str(self.live_modules / "notes.db"))
        conn.execute("CREATE TABLE kv (k TEXT)")
        conn.commit()
        conn.close()
        fixtures.build_database(self.root / "slimm.db")
        (self.root / "media").mkdir()
        self.mirrored = self.root / "bk" / "modules" / "notes.db"
        self.runs = 0

    def _backup(self, *, prune=True):
        args = argparse.Namespace(
            database_path=str(self.root / "slimm.db"), media_dir=str(self.root / "media"),
            backup_root=str(self.root / "bk"), keep=None, prune_mirror=prune,
            modules_dir=str(self.live_modules),
        )
        self.assertEqual(quiet(backup_lib.take_backup, args)[0], 0)
        db_dir = self.root / "bk" / "db"
        newest = sorted(db_dir.glob("slimm-*.db"))[-1]
        self.runs += 1
        dated = db_dir / f"slimm-2026010{self.runs}T000000Z.db"
        newest.rename(dated)
        Path(str(newest) + ".manifest.json").rename(Path(str(dated) + ".manifest.json"))

    def test_a_module_whose_data_was_deleted_leaves_the_backup(self):
        self._backup()
        self.assertTrue(self.mirrored.is_file())
        (self.live_modules / "notes.db").unlink()
        self._backup()
        self.assertFalse(self.mirrored.exists())

    def test_a_module_whose_data_the_server_still_holds_stays(self):
        self._backup()
        self._backup()
        self.assertTrue(self.mirrored.is_file())

    def test_without_the_flag_the_copy_stays(self):
        self._backup(prune=False)
        (self.live_modules / "notes.db").unlink()
        self._backup(prune=False)
        self.assertTrue(self.mirrored.is_file())

    def test_a_missing_modules_directory_empties_nothing(self):
        self._backup()
        (self.live_modules / "notes.db").unlink()
        self.live_modules.rmdir()
        self._backup()
        self.assertTrue(self.mirrored.is_file())

    def test_a_snapshot_that_still_expects_the_module_keeps_its_copy(self):
        conn = sqlite3.connect(str(self.root / "slimm.db"))
        conn.execute("INSERT INTO installed_modules (id, name, version, artifact_sha256, installed_at, data_schema,"
                     " approved_host_capabilities) VALUES ('notes', 'n', '1', 'x', 0, '{}', '[\"data.store\"]')")
        conn.commit()
        conn.close()
        self._backup()
        (self.live_modules / "notes.db").unlink()
        self._backup()
        self.assertTrue(self.mirrored.is_file())


class PruneEncryptedModuleDataTest(AgeBackupCase):
    def test_an_older_file_list_that_cannot_name_modules_stops_their_pruning(self):
        self.back_up()
        older = self._newest_snapshot()
        file_list = backup_prune_mirror.file_list_path(older)
        listed = json.loads(gzip.decompress(file_list.read_bytes()))
        named = [entry for entry in listed if entry[0] != backup_prune_mirror.MODULES]
        self.assertLess(len(named), len(listed))
        file_list.unlink()
        dated = older.rename(older.with_name("slimm-20000101T000000Z.db.age"))
        backup_prune_mirror.file_list_path(dated).write_bytes(gzip.compress(json.dumps(named).encode()))
        mirrored = self.backup_root / "modules" / "notes.db.age"
        self.assertTrue(mirrored.is_file())
        (self.live / "modules" / "notes.db").unlink()

        (code, warnings), _ = self.back_up("--prune-mirror")

        self.assertEqual(code, 0, warnings)
        self.assertTrue(mirrored.is_file(), "a module copy an older snapshot may need was deleted")


if __name__ == "__main__":
    unittest.main()
