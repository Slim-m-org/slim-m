# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Restores a scripts/backup.py snapshot into a scratch location and checks
it, rather than trusting a backup nobody has ever restored.

Five things are verified, none of them by inference:

1. The database snapshot file, copied to a fresh path and opened on its
   own with nothing else present, passes `PRAGMA integrity_check`.
2. Every row in its `attachments` table has a file in the media mirror
   named after that row's own sha256, and the file's real, recomputed
   sha256 actually matches its name - not merely that a file with that
   name exists.
3. Every user the database marks as having an avatar has a file for it
   in the avatars mirror (existence only: an avatar carries no stored
   hash of its own to compare against).
4. The space banner and icon, every profile banner, every linked-account
   picture and every kept original the database announces has a file in
   the mirror (backup_side_files.py).
5. Every module data file in the modules mirror passes its own
   `PRAGMA integrity_check`.

Exits non-zero, and names every mismatch, if anything referenced by the
database is missing or corrupt in the backup. This is the property a
"restore drill" is for: a backup that has never been restored and checked
is a guess, not a backup.

This module holds the logic; scripts/restore-drill.py is the thin CLI
entry point that imports it (see that file for the command-line usage).
"""
import argparse
import re
import shutil
import sqlite3
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

import backup_age
import backup_modules
import backup_side_files
import file_digest
import path_guard
import sealed_format
import sealed_names
import sqlite_read_only

STALE_SCRATCH_AGE_S = 6 * 60 * 60
_SCRATCH_NAME = re.compile(r"\d{8}T\d{6}Z")


def parse_args(argv):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument(
        "--backup-root", required=True, help="the root scripts/backup.py wrote into"
    )
    parser.add_argument(
        "--db-snapshot",
        default=None,
        help="an explicit snapshot path; defaults to the newest under "
        "<backup-root>/db/",
    )
    parser.add_argument(
        "--scratch-dir",
        default=None,
        help="where to restore into; defaults to a fresh directory under "
        "<backup-root>/restore-drill/",
    )
    parser.add_argument(
        "--keep-scratch",
        action="store_true",
        help="keep the default scratch directory after the run; one given "
        "with --scratch-dir is always kept; a later run without this flag removes "
        f"default copies more than {STALE_SCRATCH_AGE_S // 3600} hours old",
    )
    parser.add_argument(
        "--age-identity",
        default=None,
        help="the offline age identity file; needed when the backup is encrypted, and "
        "decrypting with it checks every authentication tag",
    )
    return parser.parse_args(argv)


def latest_snapshot(backup_root):
    snapshots = sorted(Path(backup_root, "db").glob("slimm-*.db"))
    return snapshots[-1] if snapshots else None


def restore_database(snapshot, scratch_dir):
    restored = scratch_dir / "slimm.db"
    shutil.copy2(snapshot, restored)
    return restored


def check_integrity(restored_db):
    """`ok`, or what is wrong, including a file too damaged to be queried."""
    conn = sqlite_read_only.connect(restored_db)
    try:
        return conn.execute("PRAGMA integrity_check").fetchone()[0]
    except sqlite3.DatabaseError as error:
        return f"unreadable: {error}"
    finally:
        conn.close()


def check_attachments(restored_db, mirror_dir):
    conn = sqlite_read_only.connect(restored_db)
    try:
        rows = conn.execute("SELECT sha256, size FROM attachments").fetchall()
        sealed = sealed_names.SealedBlobs(conn)
    finally:
        conn.close()

    attachments_dir = Path(mirror_dir, "attachments")
    missing, mismatched, verified = [], [], 0
    malformed = list(sealed.malformed)
    for blob, size in rows:
        try:
            name, size, expected = sealed.content_file(path_guard.sha256_hex(blob), "", size)
            path = path_guard.contained_path(attachments_dir, name)
        except path_guard.PathValidationError as error:
            malformed.append(str(error))
            continue
        if not path.is_file():
            missing.append(name)
            continue
        actual, actual_size = file_digest.sha256_of_file(path)
        if actual != expected or actual_size != size:
            mismatched.append((name, actual, size, actual_size))
            continue
        verified += 1
    return {
        "total": len(rows),
        "verified": verified,
        "missing": missing,
        "mismatched": mismatched,
        "malformed": malformed,
    }


def check_avatars(restored_db, mirror_dir):
    conn = sqlite_read_only.connect(restored_db)
    try:
        rows = conn.execute(
            "SELECT id, username FROM users WHERE avatar_updated_at IS NOT NULL AND deleted_at IS NULL"
        ).fetchall()
    finally:
        conn.close()

    avatars_dir = Path(mirror_dir, "avatars")
    missing, malformed, verified = [], [], 0
    for blob, username in rows:
        try:
            name = path_guard.avatar_uuid(blob)
            path = path_guard.contained_path(avatars_dir, sealed_names.fixed_on_disk(avatars_dir, name))
        except path_guard.PathValidationError as error:
            malformed.append(str(error))
            continue
        if not path.is_file() or path.stat().st_size == 0:
            missing.append((name, username))
            continue
        reason = sealed_format.problem(path) if path.name.endswith(sealed_names.SEALED_SUFFIX) else None
        if reason:
            malformed.append(f"avatars/{path.name} {reason}")
            continue
        verified += 1
    return {
        "total": len(rows),
        "verified": verified,
        "missing": missing,
        "malformed": malformed,
    }


def _report_attachments(restored_db, backup_root):
    attachments = check_attachments(restored_db, backup_root)
    print(
        f"attachments: {attachments['verified']}/{attachments['total']} verified, "
        f"{len(attachments['missing'])} missing, "
        f"{len(attachments['mismatched'])} hash mismatch"
    )
    for digest in attachments["missing"]:
        print(f"  MISSING    attachments/{digest}", file=sys.stderr)
    for expected, actual, expected_size, actual_size in attachments["mismatched"]:
        print(
            f"  MISMATCH   attachments/{expected} hashes to {actual} "
            f"({actual_size} bytes, expected {expected_size})",
            file=sys.stderr,
        )
    for reason in attachments["malformed"]:
        print(f"  MALFORMED  attachments: {reason}", file=sys.stderr)
    return not (
        attachments["missing"] or attachments["mismatched"] or attachments["malformed"]
    )


def _report_avatars(restored_db, backup_root):
    avatars = check_avatars(restored_db, backup_root)
    print(f"avatars: {avatars['verified']}/{avatars['total']} verified, "
          f"{len(avatars['missing'])} missing")
    for name, username in avatars["missing"]:
        print(f"  MISSING    avatars/{name} (user {username})", file=sys.stderr)
    for reason in avatars["malformed"]:
        print(f"  MALFORMED  avatars: {reason}", file=sys.stderr)
    return not (avatars["missing"] or avatars["malformed"])


def _report_side_files(restored_db, backup_root):
    side_files = backup_side_files.check(restored_db, backup_root)
    print(f"banners, icons and originals: {side_files['verified']}/{side_files['total']} "
          f"verified, {len(side_files['missing'])} missing")
    for name in side_files["missing"]:
        print(f"  MISSING    {name}", file=sys.stderr)
    for reason in side_files["malformed"]:
        print(f"  MALFORMED  {reason}", file=sys.stderr)
    return not (side_files["missing"] or side_files["malformed"])


def _report_modules(restored_db, backup_root):
    modules = backup_modules.check_modules(backup_root, restored_db)
    print(f"modules: {len(modules['verified'])}/"
          f"{len(modules['verified']) + len(modules['broken'])} data files verified")
    for name, result in modules["broken"]:
        print(f"  BROKEN     modules/{name}: {result}", file=sys.stderr)
    for name in modules["missing"]:
        print(f"  MISSING    modules/{name}", file=sys.stderr)
    return not (modules["broken"] or modules["missing"])


def _drill(snapshot, scratch_dir, backup_root):
    print(f"restoring {snapshot.name} into {scratch_dir}")
    restored_db = restore_database(snapshot, scratch_dir)

    integrity = check_integrity(restored_db)
    print(f"integrity_check: {integrity}")
    if integrity != "ok":
        print("attachments and avatars: skipped, the database failed its "
              "integrity check")
        print("FAIL")
        return 1

    ok = _report_attachments(restored_db, backup_root)
    ok = _report_avatars(restored_db, backup_root) and ok
    ok = _report_side_files(restored_db, backup_root) and ok
    ok = _report_modules(restored_db, backup_root) and ok
    print("PASS" if ok else "FAIL")
    return 0 if ok else 1


def sweep_stale_scratch(backup_root):
    """Removes default scratch copies a killed run never cleaned up.

    Copies younger than STALE_SCRATCH_AGE_S are spared, since a drill may still be using one.
    """
    cutoff = time.time() - STALE_SCRATCH_AGE_S
    root = Path(backup_root, "restore-drill")
    if not root.is_dir():
        return []
    removed = []
    for path in sorted(root.iterdir()):
        scratch = _SCRATCH_NAME.fullmatch(path.name) or path.name.startswith(".age-view-")
        if path.is_dir() and scratch and path.stat().st_mtime < cutoff:
            shutil.rmtree(path, ignore_errors=True)
            removed.append(path.name)
    return removed


def _remove_default_scratch(scratch_dir):
    shutil.rmtree(scratch_dir, ignore_errors=True)
    try:
        scratch_dir.parent.rmdir()
    except OSError:
        pass


def run(args):
    backup_root = Path(args.backup_root)
    if not backup_age.is_encrypted(backup_root):
        return _run(args, backup_root)
    try:
        which = Path(args.db_snapshot) if args.db_snapshot else "newest"
        with backup_age.plain_view(backup_root, args.age_identity, backup_root / "restore-drill", which) as view:
            return _run(backup_age.redirect(args, view), view)
    except backup_age.AgeError as error:
        print(f"FAIL: {error}", file=sys.stderr)
        return 1


def _run(args, backup_root):
    snapshot = Path(args.db_snapshot) if args.db_snapshot else latest_snapshot(backup_root)
    if snapshot is None or not snapshot.is_file():
        print(f"no database snapshot found under {backup_root}/db/", file=sys.stderr)
        return 1

    if not (args.scratch_dir or args.keep_scratch):
        swept = sweep_stale_scratch(backup_root)
        if swept:
            print(f"removed stale scratch copies left by an earlier run: {', '.join(swept)}")

    if args.scratch_dir:
        scratch_dir = Path(args.scratch_dir)
    else:
        timestamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
        scratch_dir = backup_root / "restore-drill" / timestamp
    scratch_dir.mkdir(parents=True, exist_ok=True)

    try:
        return _drill(snapshot, scratch_dir, backup_root)
    finally:
        if not args.scratch_dir and not args.keep_scratch:
            _remove_default_scratch(scratch_dir)
