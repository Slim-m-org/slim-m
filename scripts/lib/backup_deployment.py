# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A live deployment for the backup tests that the server rewrites between backups.

Each backup's snapshot is renamed to its own second, so several runs in one test keep their
order and never overwrite each other.
"""
import contextlib
import hashlib
import io
import sqlite3
from pathlib import Path

import backup_fixtures as fixtures
import backup_lib
import restore_drill_lib
import restore_lib


def quiet(call, *args):
    out = io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
        return call(*args), out.getvalue()


def stored_name(label, suffix=""):
    """Stands in for the server's HMAC name; the scripts never compute it."""
    return hashlib.sha256(label.encode()).hexdigest() + suffix


class Deployment:
    def __init__(self, root, **build):
        self.root = Path(root)
        self.database = self.root / "live" / "slimm.db"
        self.media = self.root / "live" / "media"
        self.backup_root = self.root / "backup"
        self.runs = 0
        fixtures.build_database(self.database, **build)
        for directory in ("attachments", "avatars"):
            (self.media / directory).mkdir(parents=True, exist_ok=True)

    def execute(self, sql, *parameters):
        conn = sqlite3.connect(str(self.database))
        try:
            conn.execute(sql, parameters)
            conn.commit()
        finally:
            conn.close()

    def seal(self, sha, suffix, label, ciphertext):
        """Places `ciphertext` as the sealed copy of content `sha`, recorded as the server does."""
        name = stored_name(label, suffix)
        (self.media / "attachments" / name).write_bytes(ciphertext)
        self.execute(
            "INSERT INTO sealed_blobs (sha256, suffix, stored_name, stored_size, stored_sha256) "
            "VALUES (?, ?, ?, ?, ?) ON CONFLICT (sha256, suffix) DO UPDATE SET "
            "stored_size = excluded.stored_size, stored_sha256 = excluded.stored_sha256",
            sha, suffix, name, len(ciphertext), hashlib.sha256(ciphertext).digest())
        return name

    def profile_file(self, name, stored, data):
        """Writes profile picture `name` as file `stored`, recorded as the server does."""
        for old in (name, f"{name}.sealed"):
            (self.media / "avatars" / old).unlink(missing_ok=True)
        (self.media / "avatars" / stored).write_bytes(data)
        self.execute(
            "INSERT INTO profile_files (name, stored_name, stored_size, stored_sha256) "
            "VALUES (?, ?, ?, ?) ON CONFLICT (name) DO UPDATE SET stored_name = excluded.stored_name, "
            "stored_size = excluded.stored_size, stored_sha256 = excluded.stored_sha256",
            name, stored, len(data), hashlib.sha256(data).digest())

    def back_up(self, *extra):
        """(exit code, output, snapshot) of one backup run."""
        code, out = quiet(backup_lib.run, backup_lib.parse_args([
            "--database-path", str(self.database), "--media-dir", str(self.media),
            "--backup-root", str(self.backup_root), *extra]))
        db_dir = self.backup_root / "db"
        newest = max(db_dir.glob("slimm-*.db"), key=lambda path: path.stat().st_mtime_ns)
        self.runs += 1
        snapshot = db_dir / f"slimm-20260101T0000{self.runs:02d}Z.db"
        newest.rename(snapshot)
        Path(f"{newest}.manifest.json").rename(f"{snapshot}.manifest.json")
        return code, out, snapshot

    def drill(self, snapshot):
        return quiet(restore_drill_lib.run, restore_drill_lib.parse_args([
            "--backup-root", str(self.backup_root), "--db-snapshot", str(snapshot)]))

    def restore(self, snapshot, data_dir, *extra):
        """Restores with a data key whose check always passes, since sealed blobs need one."""
        key = self.root / "data-key"
        key.write_text("a key the scripts never open")
        return quiet(restore_lib.run, restore_lib.parse_args([
            "--backup-root", str(self.backup_root), "--data-dir", str(data_dir),
            "--db-snapshot", str(snapshot), "--data-key-file", str(key),
            "--check-data-key-with", "true", *extra]))
