# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Takes a consistent backup of the database and the attachment/avatar bytes
Litestream does not cover (see deploy/README.md's "Backups" section).

The database half is a `VACUUM INTO` snapshot: SQLite runs it inside its own
read transaction, so it is a point-in-time copy even while the server keeps
writing through it in WAL mode, and the result is a single ordinary file
with no `-wal`/`-shm` siblings of its own. It does not need the server
stopped, and it does not need write access to the source (opened
`mode=ro`).

The media half exploits content addressing: every attachment and custom
emoji is named after its own sha256, so a mirror file whose size and
recomputed sha256 both match is provably already backed up and is never
re-copied, while one that has rotted or been truncated is replaced from
the live copy. Avatars are not content-addressed (one mutable file per
account), so they are copied every run, which is cheap since they are
capped and few. The space banner and icon, profile banners, linked-account
pictures and kept originals are mirrored by backup_side_files.py.
The media mirror grows by addition only unless --prune-mirror is passed, which
removes files no retained snapshot references (backup_prune_mirror.py).

This module holds the logic; scripts/backup.py is the thin CLI entry point
that imports it (see that file for the command-line usage and the docker
one-liner for running this against a live volume).

What this backup does NOT cover, and why that is not an oversight:

- The server's Ed25519 identity secret (the `server_identity.secret_key`
  column, see crates/slimm-server/src/identity.rs) is an ordinary row in the
  same database this script copies. There is no separate identity file to
  additionally exclude or protect - the database snapshot IS the thing that
  needs to be handled with the same care as the live deployment, not put in
  a public bucket next to a checksum file.
- Nothing in `deploy/.env` (LiveKit keys, Litestream credentials, ACME
  email) is touched. Those are operator secrets that never reach the
  database or the media volume, and back them up by your own means.
- Litestream's own replica is untouched and unread; run both, see
  deploy/README.md.
"""
import argparse
import json
import os
import sqlite3
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

import atomic_copy
import backup_age
import backup_modules
import backup_prune_mirror
import backup_report
import backup_side_files
import file_digest
import path_guard
import sealed_format
import sealed_names
import sqlite_read_only
import snapshot_info

EXIT_FAILED = 1
EXIT_WARNINGS = 3


def _default(env_name, fallback):
    return os.environ.get(env_name, fallback)


def _keep_count(raw):
    count = int(raw)
    if count < 1:
        raise argparse.ArgumentTypeError("must be at least 1, or omit it to keep every snapshot")
    return count


def parse_args(argv):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument(
        "--database-path",
        default=_default("SLIMM_DATABASE_PATH", "data/slimm.db"),
        help="the live SQLite file (default: $SLIMM_DATABASE_PATH or data/slimm.db)",
    )
    parser.add_argument(
        "--media-dir",
        default=_default("SLIMM_ATTACHMENTS_DIR", "data/media"),
        help="the media root holding attachments/ and avatars/ "
        "(default: $SLIMM_ATTACHMENTS_DIR or data/media)",
    )
    parser.add_argument(
        "--modules-dir",
        default=os.environ.get("SLIMM_MODULES_DIR"),
        help="the per-module data files "
        "(default: $SLIMM_MODULES_DIR, else a modules directory beside the database)",
    )
    parser.add_argument(
        "--backup-root", required=True, help="where snapshots and the media mirror live"
    )
    parser.add_argument(
        "--keep",
        type=_keep_count,
        default=None,
        help="prune database snapshots beyond this many, oldest first "
        "(default: keep every snapshot)",
    )
    parser.add_argument(
        "--prune-mirror",
        action="store_true",
        help="after the newest snapshot verifies, remove mirror files no retained snapshot "
        "references; the snapshot window is how long an erased file survives in the backup",
    )
    parser.add_argument(
        "--age-recipients",
        default=_default("SLIMM_BACKUP_AGE_RECIPIENTS", "") or None,
        help="an age recipient file: write the snapshot and module files encrypted to it "
        "(default: $SLIMM_BACKUP_AGE_RECIPIENTS, else plain)",
    )
    return parser.parse_args(argv)


def vacuum_into(source_db, dest_db):
    conn = sqlite_read_only.connect(source_db)
    try:
        conn.execute("VACUUM INTO ?", (str(dest_db),))
    finally:
        conn.close()


def sync_attachments(snapshot_db, source_media_dir, mirror_dir):
    source_dir = Path(source_media_dir, "attachments")
    dest_dir = Path(mirror_dir, "attachments")
    dest_dir.mkdir(parents=True, exist_ok=True)

    conn = sqlite3.connect(str(snapshot_db))
    rows = conn.execute("SELECT sha256, size FROM attachments").fetchall()
    sealed = sealed_names.SealedBlobs(conn)
    conn.close()

    copied, already_present, missing_source, repaired = 0, 0, [], 0
    malformed, damaged_source, mismatched = list(sealed.malformed), [], []
    for blob, size in rows:
        try:
            name, size, digest = sealed.content_file(path_guard.sha256_hex(blob), "", size)
            dest = path_guard.contained_path(dest_dir, name)
            src = path_guard.contained_path(source_dir, name)
        except path_guard.PathValidationError as error:
            malformed.append(str(error))
            continue
        if _mirror_is_intact(dest, digest, size):
            already_present += 1
            continue
        was_present = dest.is_file()
        if not src.is_file():
            missing_source.append(name)
            continue
        if sealed.is_sealed(path_guard.sha256_hex(blob), name[64:]) and _damaged(src, damaged_source, name):
            continue
        if was_present:
            repaired += 1
        if not _copy_matching(src, dest, digest, size):
            mismatched.append(name)
        copied += 1
    return {
        "total": len(rows),
        "copied": copied,
        "repaired": repaired,
        "already_present": already_present,
        "missing_source": missing_source,
        "malformed": malformed,
        "damaged_source": damaged_source,
        "mismatched": mismatched,
    }


def _copy_matching(src, dest, digest, size):
    """Copies src to dest, once more if the copy misses its snapshot digest; returns whether it matches."""
    for _ in range(2):
        _independent_copy(src, dest)
        if _mirror_is_intact(dest, digest, size):
            return True
    return False


def _damaged(src, found, name):
    """Records a source that is not a well-formed sealed blob, so it never replaces a mirror copy."""
    reason = sealed_format.problem(src)
    if reason:
        found.append(f"{name} {reason}")
    return bool(reason)


def _mirror_is_intact(dest, digest, size):
    """The size is checked first because a truncated file needs no hashing."""
    if not dest.is_file() or dest.stat().st_size != size:
        return False
    try:
        return file_digest.sha256_of_file(dest)[0] == digest
    except OSError:
        return False


def sync_avatars(snapshot_db, source_media_dir, mirror_dir):
    source_dir = Path(source_media_dir, "avatars")
    dest_dir = Path(mirror_dir, "avatars")
    dest_dir.mkdir(parents=True, exist_ok=True)

    conn = sqlite3.connect(str(snapshot_db))
    rows = conn.execute(
        "SELECT id FROM users WHERE avatar_updated_at IS NOT NULL AND deleted_at IS NULL"
    ).fetchall()
    conn.close()

    copied, missing_source, malformed, damaged_source = 0, [], [], []
    for (blob,) in rows:
        try:
            name = sealed_names.fixed_on_disk(source_dir, path_guard.avatar_uuid(blob))
            src = path_guard.contained_path(source_dir, name)
            dest = path_guard.contained_path(dest_dir, name)
        except path_guard.PathValidationError as error:
            malformed.append(str(error))
            continue
        if not src.is_file():
            missing_source.append(name)
            continue
        if name.endswith(sealed_names.SEALED_SUFFIX) and _damaged(src, damaged_source, f"avatars/{name}"):
            continue
        _independent_copy(src, dest)
        copied += 1
    return {
        "total": len(rows),
        "copied": copied,
        "missing_source": missing_source,
        "malformed": malformed,
        "damaged_source": damaged_source,
    }


def _independent_copy(src, dest):
    atomic_copy.copy(src, dest)


def prune_snapshots(db_dir, keep):
    if keep is None:
        return []
    if keep < 1:
        raise ValueError(f"keep must be at least 1, got {keep}")
    snapshots = sorted([*Path(db_dir).glob("slimm-*.db"), *Path(db_dir).glob(f"slimm-*.db{backup_age.SUFFIX}")])
    stale = snapshots[:-keep]
    removed = []
    for snap in stale:
        snap.unlink(missing_ok=True)
        backup_age.digest_path(snap).unlink(missing_ok=True)
        Path(str(snap) + ".manifest.json").unlink(missing_ok=True)
        removed.append(snap.name)
    return removed


def _prune_mirror(args, backup_root, db_dir):
    if not getattr(args, "prune_mirror", False):
        return [], []
    if getattr(args, "age_recipients", None):
        return [], ["the mirror was not pruned: pruning needs plain snapshots to read, and "
                    "this backup is encrypted"]
    pruned = backup_prune_mirror.prune(backup_root, db_dir.glob("slimm-*.db"))
    if pruned is None:
        return [], ["the mirror was not pruned: a snapshot failed its integrity check or could "
                    "not be read"]
    return pruned, []


def _age_warnings(backup_root, age_recipients):
    leftover = backup_age.plaintext_snapshots(backup_root) if age_recipients else []
    if not leftover:
        return []
    return [f"{len(leftover)} plain snapshot(s) from before encryption was turned on are still in "
            "db/ and are not encrypted; delete them once the encrypted ones are verified"]


def take_backup(args):
    """Takes one backup and returns its exit code with the warnings of a run that completed.

    EXIT_WARNINGS means the snapshot and mirrors were written but the live deployment
    has gaps the backup could not close; EXIT_FAILED means something was not backed up.
    """
    source_db = Path(args.database_path)
    if not source_db.is_file():
        print(f"no database at {source_db}", file=sys.stderr)
        return EXIT_FAILED, []

    backup_root = Path(args.backup_root)
    db_dir = backup_root / "db"
    try:
        db_dir.mkdir(parents=True, exist_ok=True)
    except PermissionError:
        print(f"cannot write to {backup_root}. The compose backup service runs as root "
              "without the right to write into another user's directory, so give the "
              "backup directory to root (chown root:root).", file=sys.stderr)
        return EXIT_FAILED, []

    timestamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    age_recipients = getattr(args, "age_recipients", None)
    try:
        if age_recipients:
            with backup_age.staging(backup_root, timestamp) as work_dir:
                return _take(args, source_db, backup_root, work_dir, timestamp)
        return _take(args, source_db, backup_root, None, timestamp)
    except backup_age.AgeError as error:
        print(f"encrypting the backup failed: {error}", file=sys.stderr)
        return EXIT_FAILED, []


def _take(args, source_db, backup_root, work_dir, timestamp):
    """One backup; with a work_dir the snapshot and module files are staged there and sealed with age."""
    db_dir = backup_root / "db"
    age_recipients = getattr(args, "age_recipients", None)
    snapshot_dir = work_dir or db_dir
    dest_db = snapshot_dir / f"slimm-{timestamp}.db"
    partial_db = snapshot_dir / f".slimm-{timestamp}.db.partial"

    t0 = time.time()
    try:
        vacuum_into(source_db, partial_db)
        os.replace(partial_db, dest_db)
    finally:
        partial_db.unlink(missing_ok=True)
    vacuum_seconds = time.time() - t0
    snapshot_bytes = dest_db.stat().st_size

    attachments = sync_attachments(dest_db, args.media_dir, backup_root)
    avatars = sync_avatars(dest_db, args.media_dir, backup_root)
    side_files = backup_side_files.sync(dest_db, args.media_dir, backup_root)
    modules_dir = getattr(args, "modules_dir", None) or str(source_db.parent / "modules")
    modules = backup_modules.backup_modules(modules_dir, work_dir or backup_root)
    encryption = None
    final_db = dest_db
    if age_recipients:
        encryption = _seal(dest_db, db_dir, work_dir, backup_root, age_recipients)
        final_db = db_dir / f"{dest_db.name}{backup_age.SUFFIX}"
    removed = prune_snapshots(db_dir, args.keep)
    mirror_pruned, prune_warnings = _prune_mirror(args, backup_root, db_dir)
    prune_warnings += _age_warnings(backup_root, age_recipients)

    manifest = {
        "created_at": timestamp,
        "source_database": str(source_db),
        "source_media_dir": str(args.media_dir),
        "vacuum_seconds": round(vacuum_seconds, 3),
        "snapshot_bytes": snapshot_bytes,
        "schema_version": snapshot_info.schema_version(dest_db),
        "attachments": attachments,
        "avatars": avatars,
        "side_files": side_files,
        "modules": modules,
        "encryption": encryption,
        "pruned_snapshots": removed,
        "pruned_mirror_files": mirror_pruned,
        "not_covered": [
            "operator secrets in deploy/.env (LiveKit, Litestream, ACME)",
        ],
    }
    Path(str(final_db) + ".manifest.json").write_text(json.dumps(manifest, indent=2))
    backup_report.print_report(final_db, manifest, removed)

    warnings = backup_report.warnings_for(attachments, avatars, side_files) + prune_warnings
    for warning in warnings:
        print(f"backup completed, but {warning}", file=sys.stderr)
    if modules["failed"]:
        print("backup completed, but a module data file could not be copied", file=sys.stderr)
        return EXIT_FAILED, warnings
    return (EXIT_WARNINGS if warnings else 0), warnings


def _seal(dest_db, db_dir, work_dir, backup_root, recipients_file):
    sealed = db_dir / f"{dest_db.name}{backup_age.SUFFIX}"
    digest = backup_age.encrypt(dest_db, sealed, recipients_file)
    modules = backup_age.seal_modules(work_dir, backup_root, recipients_file)
    return {"age": True, "snapshot": sealed.name, "snapshot_sha256": digest, "modules": modules}


def run(args):
    return take_backup(args)[0]
