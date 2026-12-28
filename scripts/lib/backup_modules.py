# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Backs up and checks the per-module data files (`<modules_dir>/<id>.db`).

Each module keeps its structured data in its own small SQLite file (decision
0091), so none of it is in the main database snapshot. Every file is copied
with `VACUUM INTO`, like the main database, so a module writing in WAL mode
never leaves a torn copy. The mirror keeps the latest copy of each file under
`<backup-root>/modules/`; it is taken moments after the main snapshot, not in
the same transaction.
"""
import json
import re
import sqlite3
import shutil
from pathlib import Path
from urllib.parse import quote

import sealed_database
import sqlite_read_only

# The same charset the server accepts as a module id, so a stray file is never mirrored.
_FILE_NAME = re.compile(r"^[a-z0-9][a-z0-9-]{0,63}\.db$")


def module_files_named(name):
    """Whether `name` is the file name of a module data file."""
    return bool(_FILE_NAME.match(name))


def module_files(modules_dir):
    directory = Path(modules_dir)
    if not directory.is_dir():
        return []
    return sorted(
        path for path in directory.iterdir() if path.is_file() and _FILE_NAME.match(path.name)
    )


def _vacuum_with(uri, dest):
    conn = sqlite3.connect(uri, uri=True)
    try:
        conn.execute("VACUUM INTO ?", (str(dest),))
    finally:
        conn.close()


def _fingerprint(source):
    stat = source.stat()
    return stat.st_size, stat.st_mtime_ns


def _vacuum_into(source, dest):
    """Copies [source] read-only; an idle WAL file on a read-only mount has no `-shm`
    and cannot get one, so it is read `immutable` and kept only if it did not change."""
    base = f"file:{quote(str(source.resolve()), safe='/')}?mode=ro"
    try:
        _vacuum_with(base, dest)
        return
    except sqlite3.OperationalError:
        if Path(f"{source}-wal").exists():
            raise
    before = _fingerprint(source)
    dest.unlink(missing_ok=True)
    _vacuum_with(f"{base}&immutable=1", dest)
    if _fingerprint(source) != before or Path(f"{source}-wal").exists():
        raise sqlite3.OperationalError("the file changed while it was copied")


def _drop_sealed_twin(dest):
    """A fresh plain copy must not sit beside an older encrypted one, which a restore would prefer."""
    for suffix in (".age", ".age.sha256"):
        Path(f"{dest}{suffix}").unlink(missing_ok=True)


def _copy_sealed(source_db, sources, dest_dir):
    """Mirrors the encrypted copies the server makes, each with the digest it is checked against.

    Answers what was copied, and why the server could not copy the others.
    """
    copied, failed = [], []
    with sealed_database.asked(source_db, "modules") as folder:
        for source in sources:
            error = folder / f"{source.name}{sealed_database.ERROR_SUFFIX}"
            if error.is_file():
                failed.append(f"{source.name}: {error.read_text()}")
                continue
            digest = f"{source.name}{sealed_database.DIGEST_SUFFIX}"
            partial = dest_dir / f".{source.name}.partial"
            shutil.copyfile(folder / source.name, partial)
            shutil.copyfile(folder / digest, dest_dir / digest)
            partial.replace(dest_dir / source.name)
            _drop_sealed_twin(dest_dir / source.name)
            copied.append(source.name)
    return copied, failed


def _backup_sealed(source_db, sources, dest_dir):
    try:
        copied, failed = _copy_sealed(source_db, sources, dest_dir)
    except (sqlite3.Error, OSError) as error:
        return {"total": len(sources), "copied": [], "failed": [f"encrypted module files: {error}"]}
    return {"total": len(sources), "copied": copied, "failed": failed}


def backup_modules(modules_dir, backup_root, source_db=None):
    dest_dir = Path(backup_root, "modules")
    sources = module_files(modules_dir)
    copied, failed = [], []
    if sources:
        dest_dir.mkdir(parents=True, exist_ok=True)
    if sources and source_db and sealed_database.is_sealed(source_db):
        return _backup_sealed(source_db, sources, dest_dir)
    for source in sources:
        dest = dest_dir / source.name
        partial = dest_dir / f".{source.name}.partial"
        try:
            partial.unlink(missing_ok=True)
            _vacuum_into(source, partial)
            partial.replace(dest)
            _drop_sealed_twin(dest)
            Path(f"{dest}{sealed_database.DIGEST_SUFFIX}").unlink(missing_ok=True)
            copied.append(source.name)
        except sqlite3.Error as error:
            failed.append(f"{source.name}: {error}")
        finally:
            partial.unlink(missing_ok=True)
    return {"total": len(sources), "copied": copied, "failed": failed}


def expected_module_files(db_path):
    """File names of the installed modules the main database says keep data.

    A module keeps a file only with a `data` section and an approved `data.store`.
    A snapshot from before the module tables existed expects none.
    """
    conn = sqlite_read_only.connect(db_path)
    try:
        rows = conn.execute(
            "SELECT id, data_schema, approved_host_capabilities FROM installed_modules"
        ).fetchall()
    except sqlite3.OperationalError:
        return []
    finally:
        conn.close()
    names = []
    for module_id, data_schema, approved in rows:
        try:
            has_data = json.loads(data_schema) is not None
            approved_store = "data.store" in json.loads(approved)
        except (TypeError, ValueError):
            continue
        if has_data and approved_store:
            names.append(f"{module_id}.db")
    return sorted(names)


def check_modules(backup_root, restored_db=None):
    """Opens every mirrored file on its own and runs `PRAGMA integrity_check`.

    With `restored_db`, also reports the files the installed modules should have had.
    """
    verified, broken = [], []
    for path in module_files(Path(backup_root, "modules")):
        if sealed_database.is_sealed(path):
            result = sealed_database.module_integrity(path)
            (verified if result == "ok" else broken).append((path.name, result))
            continue
        conn = sqlite3.connect(f"file:{quote(str(path.resolve()), safe='/')}?mode=ro", uri=True)
        try:
            result = conn.execute("PRAGMA integrity_check").fetchone()[0]
        except sqlite3.DatabaseError as error:
            result = f"unreadable: {error}"
        finally:
            conn.close()
        (verified if result == "ok" else broken).append((path.name, result))
    missing = []
    if restored_db is not None:
        mirrored = {path.name for path in module_files(Path(backup_root, "modules"))}
        missing = [name for name in expected_module_files(restored_db) if name not in mirrored]
    return {"verified": [n for n, _ in verified], "broken": broken, "missing": missing}
