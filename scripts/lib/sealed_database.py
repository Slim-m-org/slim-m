# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Backing up a database the server encrypts (SLIMM_DATABASE_SEALING), without its key.

The backup never holds the key, so it cannot snapshot such a database itself: it asks the running
server, by a file in the status directory, and the server puts an encrypted copy beside the
database. With the main copy comes `<name>.facts`, a small plain database with what the media
checks need and nothing members wrote. Everything here that reads a snapshot reads its facts.
"""
import json
import os
import shutil
import sqlite3
import time
import uuid
from contextlib import contextmanager
from pathlib import Path

import file_digest

FACTS_SUFFIX = ".facts"
DIGEST_SUFFIX = ".sha256"
ERROR_SUFFIX = ".error"
PLAIN_HEADER = b"SQLite format 3\0"
REQUEST = "snapshot-request"
FOLDER = "sealed-snapshot"
WAIT_SECONDS = 60 * 60


class SealedError(sqlite3.DatabaseError):
    """An encrypted database could not be snapshotted, or its copy is not what was written."""


def is_sealed(path):
    """Whether the file is an encrypted database, by its first bytes."""
    try:
        with Path(path).open("rb") as handle:
            head = handle.read(len(PLAIN_HEADER))
    except OSError:
        return False
    return bool(head) and head != PLAIN_HEADER


def has_sealed_header(path):
    """Whether the file is an encrypted database of whole pages, and not a damaged plain one.

    The encryption leaves bytes 16 to 23 as SQLite writes them: the page size, and at the end
    three numbers that never change.
    """
    if not is_sealed(path):
        return False
    with Path(path).open("rb") as handle:
        head = handle.read(24)
    page = int.from_bytes(head[16:18], "big")
    page = 65536 if page == 1 else page
    is_page = page >= 512 and page & (page - 1) == 0
    return is_page and head[21:24] == b"\x40\x20\x20" and Path(path).stat().st_size % page == 0


def is_sealed_snapshot(path):
    """An encrypted copy the server made, not a damaged plain one, which begins as strangely."""
    return is_sealed(path) and facts_path(path).is_file()


def facts_path(database):
    return Path(f"{database}{FACTS_SUFFIX}")


def readable(database):
    """The file to query about `database`: itself, or the facts beside an encrypted one."""
    facts = facts_path(database)
    return facts if is_sealed(database) and facts.is_file() else Path(database)


def integrity(database):
    """`ok` when an encrypted copy is byte for byte what the server wrote, which it had checked."""
    facts = facts_path(database)
    if not facts.is_file():
        return f"unreadable: not a SQLite database, or an encrypted one without {facts.name}"
    conn = sqlite3.connect(facts.resolve().as_uri() + "?mode=ro", uri=True)
    try:
        digest = conn.execute("SELECT sha256 FROM sealed_snapshot").fetchone()[0]
    except (sqlite3.DatabaseError, TypeError) as error:
        return f"{facts.name} is unreadable: {error}"
    finally:
        conn.close()
    return _matches(database, digest)


def module_integrity(copy):
    try:
        digest = Path(f"{copy}{DIGEST_SUFFIX}").read_text().strip()
    except OSError:
        return "encrypted, and no digest was recorded with it"
    return _matches(copy, digest)


def _matches(path, digest):
    found = file_digest.sha256_of_file(path)[0]
    return "ok" if found == digest else "does not match the digest recorded when it was written"


def move(source, dest):
    """Renames a snapshot, its facts first, so an encrypted one never stands without them."""
    if facts_path(source).is_file():
        os.replace(facts_path(source), facts_path(dest))
    os.replace(source, dest)


def copy_facts(source, dest):
    if facts_path(source).is_file():
        shutil.copy2(facts_path(source), facts_path(dest))


def remove(snapshot):
    Path(snapshot).unlink(missing_ok=True)
    facts_path(snapshot).unlink(missing_ok=True)


@contextmanager
def asked(source_db, what, wait_seconds=WAIT_SECONDS):
    """The folder with the server's encrypted copies of `what` ("main" or "modules")."""
    status_dir = Path(os.environ.get("SLIMM_BACKUP_STATUS_DIR") or "/backup-status")
    name = uuid.uuid4().hex
    request = status_dir / REQUEST
    partial = status_dir / f".{REQUEST}.partial"
    try:
        partial.write_text(f"{what} {name}\n")
        os.replace(partial, request)
    except OSError as error:
        raise SealedError(f"the database is encrypted, so the server must snapshot it, and it "
                          f"cannot be asked: {error}") from error
    try:
        folder = Path(source_db).parent / FOLDER / name
        _wait(folder / "done.json", wait_seconds)
        yield folder
    finally:
        request.unlink(missing_ok=True)


def _wait(done, wait_seconds):
    until = time.monotonic() + wait_seconds
    while not done.is_file():
        if time.monotonic() > until:
            raise SealedError("the database is encrypted, so the server must snapshot it, and it "
                              "did not answer. It must be running, with SLIMM_BACKUP_STATUS_DIR "
                              "naming the directory the backup writes its status into")
        time.sleep(0.5)
    error = json.loads(done.read_text()).get("error")
    if error:
        raise SealedError(f"the server could not snapshot the encrypted database: {error}")


def snapshot_into(source_db, dest):
    with asked(source_db, "main") as folder:
        copy = folder / "slimm.db"
        shutil.copyfile(facts_path(copy), facts_path(dest))
        shutil.copyfile(copy, dest)
    problem = integrity(dest)
    if problem != "ok":
        raise SealedError(f"the copied snapshot {problem}")
