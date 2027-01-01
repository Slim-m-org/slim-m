# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""An encrypted database through backup, drill and restore, with a stand-in for the server.

The server's half is held to the same files by tests/it_infra/database_sealing.rs.
"""
import contextlib
import hashlib
import io
import os
import shutil
import sqlite3
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock

import backup_lib
import backup_modules
import restore_drill_lib
import restore_key
import restore_lib
import restore_sessions
import sealed_database
import snapshot_info

SEALED = b"\x91" * 4096


class FakeServer(threading.Thread):
    """Answers snapshot requests as the server does, with fixed noise for the encrypted copies."""

    def __init__(self, data, status, error=None):
        super().__init__(daemon=True)
        self.data, self.status, self.error = data, status, error
        self.stop = threading.Event()

    def run(self):
        answered = None
        while not self.stop.wait(0.02):
            try:
                what, name = (self.status / sealed_database.REQUEST).read_text().split()
            except (OSError, ValueError):
                continue
            if name != answered:
                self._answer(what, self.data / sealed_database.FOLDER / name)
                answered = name

    def _answer(self, what, folder):
        folder.mkdir(parents=True)
        if what == "main":
            (folder / "slimm.db").write_bytes(SEALED)
            write_facts(folder / "slimm.db.facts", hashlib.sha256(SEALED).hexdigest())
        else:
            (folder / "notes.db").write_bytes(SEALED)
            (folder / "notes.db.sha256").write_text(hashlib.sha256(SEALED).hexdigest())
        error = "null" if self.error is None else f'"{self.error}"'
        (folder / "done.json").write_text(f'{{"error": {error}}}')


def write_facts(path, digest):
    conn = sqlite3.connect(path)
    conn.executescript(
        "CREATE TABLE _sqlx_migrations (version, success); INSERT INTO _sqlx_migrations VALUES (321, 1);"
        "CREATE TABLE attachments (sha256, size, original_size);"
        "CREATE TABLE users (id, username, avatar_updated_at, banner_updated_at, call_tile_picture_updated_at, deleted_at);"
        "CREATE TABLE space_settings (id, banner_updated_at, icon_updated_at);"
        "CREATE TABLE installed_modules (id, data_schema, approved_host_capabilities);"
        """INSERT INTO installed_modules VALUES ('notes', '{}', '["data.store"]');"""
        f"CREATE TABLE sealed_snapshot AS SELECT '{digest}' AS sha256, 4096 AS size;"
    )
    content = b"a picture"
    conn.execute("INSERT INTO attachments VALUES (?, ?, 0)", (hashlib.sha256(content).digest(), len(content)))
    conn.commit()
    conn.close()


class SealedDatabaseTest(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        self.data, self.status, self.backup = (self.root / name for name in ("data", "status", "backup"))
        for folder in (self.data / "modules", self.data / "media/attachments", self.status):
            folder.mkdir(parents=True)
        (self.data / "slimm.db").write_bytes(SEALED)
        (self.data / "modules/notes.db").write_bytes(SEALED)
        content = b"a picture"
        (self.data / "media/attachments" / hashlib.sha256(content).hexdigest()).write_bytes(content)
        environment = mock.patch.dict(os.environ, {"SLIMM_BACKUP_STATUS_DIR": str(self.status)})
        environment.start()
        self.addCleanup(environment.stop)

    def serve(self, error=None):
        server = FakeServer(self.data, self.status, error)
        server.start()
        self.addCleanup(server.join)
        self.addCleanup(server.stop.set)

    def quietly(self, call, *arguments):
        self.said = io.StringIO()
        with contextlib.redirect_stdout(self.said), contextlib.redirect_stderr(self.said):
            return call(*arguments)

    def take(self):
        args = backup_lib.parse_args([
            "--database-path", str(self.data / "slimm.db"), "--media-dir", str(self.data / "media"),
            "--modules-dir", str(self.data / "modules"), "--backup-root", str(self.backup)])
        return self.quietly(backup_lib.run, args)

    def drill(self):
        return self.quietly(restore_drill_lib.run, restore_drill_lib.parse_args(["--backup-root", str(self.backup)]))

    def test_the_backup_is_whole_and_passes_its_drill(self):
        self.serve()
        self.assertEqual(self.take(), 0, self.said.getvalue())
        snapshot = restore_drill_lib.latest_snapshot(self.backup)
        self.assertEqual(snapshot.read_bytes(), SEALED)
        self.assertEqual(snapshot_info.schema_version(snapshot), 321)
        self.assertEqual(self.drill(), 0, self.said.getvalue())
        self.assertIn("attachments: 1/1 verified", self.said.getvalue())
        self.assertIn("modules: 1/1 data files verified", self.said.getvalue())
        self.assertFalse((self.status / sealed_database.REQUEST).exists())

    def test_a_changed_byte_fails_the_drill(self):
        self.serve()
        self.assertEqual(self.take(), 0, self.said.getvalue())
        for path in (restore_drill_lib.latest_snapshot(self.backup), self.backup / "modules/notes.db"):
            path.write_bytes(SEALED[:-1] + b"\x00")
            self.assertEqual(self.drill(), 1, path)
            path.write_bytes(SEALED)
        self.assertEqual(self.drill(), 0)

    def test_a_server_that_fails_or_is_silent_fails_the_backup(self):
        with self.assertRaisesRegex(sealed_database.SealedError, "did not answer"):
            with sealed_database.asked(self.data / "slimm.db", "main", wait_seconds=0.1):
                pass
        self.serve(error="the disk is full")
        with self.assertRaisesRegex(sealed_database.SealedError, "the disk is full"):
            self.take()
        failed = backup_modules.backup_modules(self.data / "modules", self.backup, self.data / "slimm.db")
        self.assertIn("the disk is full", failed["failed"][0])
        self.assertEqual(list((self.backup / "db").iterdir()), [])

    def test_a_module_the_server_could_not_copy_costs_only_itself(self):
        (self.data / "modules/broken.db").write_bytes(SEALED)
        folder = self.root / "answer"
        folder.mkdir()
        (folder / "notes.db").write_bytes(SEALED)
        (folder / "notes.db.sha256").write_text("digest")
        (folder / "broken.db.error").write_text("it is damaged")
        answered = contextlib.nullcontext(folder)
        with mock.patch.object(sealed_database, "asked", return_value=answered):
            result = backup_modules.backup_modules(self.data / "modules", self.backup, self.data / "slimm.db")
        self.assertEqual(result["copied"], ["notes.db"])
        self.assertEqual(result["failed"], ["broken.db: it is damaged"])

    def test_pruning_removes_the_facts_with_the_snapshot(self):
        self.serve()
        self.take()
        db = self.backup / "db"
        first = restore_drill_lib.latest_snapshot(self.backup)
        later = db / "slimm-29990101T000000Z.db"
        shutil.copy2(first, later)
        sealed_database.copy_facts(first, later)
        backup_lib.prune_snapshots(db, 1)
        left = {path.name for path in db.iterdir() if ".manifest" not in path.name}
        self.assertEqual(left, {later.name, f"{later.name}.facts"})

    def test_a_restore_needs_the_key_and_leaves_the_sign_out_to_the_server(self):
        self.serve()
        self.take()
        snapshot = restore_drill_lib.latest_snapshot(self.backup)
        self.assertTrue(restore_key.is_sealed(snapshot))
        self.assertTrue(restore_key.holds_sealed_seed(snapshot))
        self.assertEqual(restore_sessions.revoke_all(self.data / "slimm.db"), [])
        self.assertTrue((self.data / restore_sessions.REVOKE_AT_START).is_file())
        self.assertEqual((self.data / "slimm.db").read_bytes(), SEALED)

    def test_a_restore_never_puts_the_key_beside_an_encrypted_database(self):
        self.serve()
        self.take()
        key, restored = self.root / "key-copy", self.root / "restored"
        key.write_text("c2VjcmV0")
        code = self.quietly(restore_lib.run, restore_lib.parse_args([
            "--backup-root", str(self.backup), "--data-dir", str(restored),
            "--data-key-file", str(key), "--check-data-key-with", "true"]))
        self.assertEqual(code, 0, self.said.getvalue())
        self.assertEqual((restored / "slimm.db").read_bytes(), SEALED)
        self.assertFalse((restored / restore_key.KEY_FILE).exists())
        self.assertIn("not put beside it", self.said.getvalue())


if __name__ == "__main__":
    unittest.main()
