# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Puts a scripts/backup.py backup back into a data directory a server can start on.

The backup is checked first, the way restore-drill.py checks it, and nothing
is written when it fails. Then the snapshot becomes `slimm.db`, and every file
that snapshot references is copied out of the mirror: attachments, avatars,
the banners, icons and kept originals of backup_side_files.py, and the module
data files. Files the mirror holds for rows since deleted are left behind.
restore_plan.py decides which files are copied, already there, or missing.

`--before-migration N` also finds the copy the server itself made before an
update, in the data directory, and needs no backup for that one.

The server must be stopped. A data directory that already holds a database is
refused unless --force, which moves the old database aside instead of
deleting it. docs/OPERATING.md, Backups and restore, has the commands.
"""
import argparse
import os
import shutil
import sys
from datetime import datetime, timezone
from pathlib import Path

import backup_age
import restore_drill_lib
import restore_key
import restore_plan
import restore_pre_update
import restore_sessions
import snapshot_info

try:
    import fcntl
except ImportError:
    fcntl = None

# The uid and gid the server image runs as.
SERVER_OWNER = "65532:65532"
KEY_FILE = restore_key.KEY_FILE
# The server's own leftover sweep removes this prefix, should a restore be cut off mid-copy.
PARTIAL_PREFIX = ".tmp-restore-"
# Where SQLite keeps its pending, reserved and shared locks: one byte each, then 510 shared.
SQLITE_LOCK_START, SQLITE_LOCK_LENGTH = 0x40000000, 512


def _owner(raw):
    try:
        uid, gid = (int(part) for part in raw.split(":"))
    except ValueError:
        raise argparse.ArgumentTypeError("must be UID:GID, for example 65532:65532") from None
    return uid, gid


def parse_args(argv):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--backup-root", default=None,
                        help="the root scripts/backup.py wrote into; not needed for a copy the server made before an update")
    parser.add_argument("--data-dir", required=True,
                        help="the server's data directory, /data in the compose deployment")
    parser.add_argument("--db-snapshot", default=None,
                        help="an explicit snapshot path; defaults to the newest under <backup-root>/db/")
    parser.add_argument("--data-key-file", default=None,
                        help=f"your copy of {KEY_FILE}, placed beside the database unless that is encrypted; "
                        "leave it out when the key is in SLIMM_DATA_KEY")
    parser.add_argument("--key-in-environment", action="store_true",
                        help="the deployment holds the key in SLIMM_DATA_KEY or SLIMM_DATA_KEY_FILE: "
                        "--data-key-file is then only checked, never copied into the data directory")
    parser.add_argument("--server-image", default=None,
                        help="the server image that runs `slimm-server check-data-key` "
                        f"(default {restore_key.default_image()})")
    parser.add_argument("--skip-key-check", action="store_true",
                        help="restore a sealed database although the key check refused the key, "
                        "could not run, or nothing here can run it (the compose restore container "
                        "has no docker); a refusal is then printed as a warning")
    parser.add_argument("--check-data-key-with", default=None, metavar="COMMAND",
                        help="a command that runs `slimm-server check-data-key`, with {db}, {key} "
                        "and {media} standing for the snapshot, the key file and the backup root "
                        "whose avatars/ it may try; for hosts where docker is not the way")
    parser.add_argument("--age-identity", default=None,
                        help="the offline age identity file; needed when the backup is encrypted")
    parser.add_argument("--owner", type=_owner, default=_owner(SERVER_OWNER),
                        help=f"who owns the restored files when run as root (default {SERVER_OWNER}, "
                        "the user the server image runs as)")
    parser.add_argument("--force", action="store_true",
                        help="restore over an existing database, which is moved aside first")
    parser.add_argument("--revoke-sessions", action=argparse.BooleanOptionalAction, default=None,
                        help="sign every member out of the restored database, so a login revoked "
                        "after the snapshot stays revoked (default: on with --force)")
    parser.add_argument("--allow-missing-files", action="store_true",
                        help="restore the database and every file the backup does hold, and list "
                        "the files it lacks, instead of refusing")
    parser.add_argument("--list", action="store_true",
                        help="list the snapshots with the migration each is at, and restore nothing")
    parser.add_argument("--before-migration", type=int, default=None, metavar="N", action="append",
                        help="restore the newest snapshot without migration N, the number in "
                        "an older server's 'migration N was previously applied but is missing'; "
                        "give it once for each number the server has named")
    return parser.parse_args(argv)


def _list(backup_root, out=None):
    for snapshot, version in snapshot_info.snapshots(backup_root):
        print(f"{snapshot}  {snapshot_info.describe(version)}", file=out)


def _choose_snapshot(args, backup_root):
    """The snapshot to restore, or None with the reason it is not the one asked for."""
    limits = args.before_migration
    named = ", ".join(str(limit) for limit in limits or [])
    if args.db_snapshot:
        snapshot = Path(args.db_snapshot)
        version = snapshot_info.schema_version(snapshot) if snapshot.is_file() else None
        if limits and not snapshot_info.holds_none(snapshot, limits):
            return None, (f"{snapshot.name} is at {snapshot_info.describe(version)}, "
                          f"not before migration {named}")
        return snapshot, None
    if not limits:
        return restore_drill_lib.latest_snapshot(backup_root), None
    snapshot = snapshot_info.newest_before(backup_root, limits)
    if snapshot is None:
        return None, f"no snapshot under {backup_root}/db/ is from before migration {named}"
    return snapshot, None


def _copy_into_place(source, dest, partial):
    """A cut-off copy never sits under the real name, and the file it replaces survives until the rename."""
    _copy_whole(source, partial)
    os.replace(partial, dest)


def _copy_whole(source, partial):
    """Copies to `partial`, or leaves nothing of it behind when the copy fails (a full disk, say)."""
    try:
        shutil.copy2(source, partial)
    except BaseException:
        Path(partial).unlink(missing_ok=True)
        raise


def _copy_media(plan):
    for source, dest in plan.copies:
        dest.parent.mkdir(parents=True, exist_ok=True)
        _copy_into_place(source, dest, dest.with_name(PARTIAL_PREFIX + dest.name))
    return len(plan.copies)


def _move_aside(database, stamp):
    """Keeps a database being replaced, with its WAL, under a name nothing opens."""
    moved = []
    for suffix in ("", "-wal", "-shm"):
        current = Path(str(database) + suffix)
        if current.exists():
            kept = Path(f"{database}.before-restore-{stamp}{suffix}")
            current.rename(kept)
            moved.append(kept.name)
    return moved


def _copy_modules(plan, modules_dir, stamp):
    """Replaces each module data file, moving the old one aside with the WAL that would replay onto the new."""
    if plan.modules:
        modules_dir.mkdir(parents=True, exist_ok=True)
    moved = []
    for source in plan.modules:
        dest = modules_dir / source.name
        partial = modules_dir / f".{source.name}.restoring"
        _copy_whole(source, partial)
        moved += _move_aside(dest, stamp)
        os.replace(partial, dest)
    return len(plan.modules), moved


def _same_key(placed, key_file):
    """Whether both files hold one key; a placed key this user cannot read counts as different, so it is kept."""
    try:
        return placed.samefile(key_file) or placed.read_bytes() == Path(key_file).read_bytes()
    except OSError:
        return False


def _place_key(key_file, data_dir, stamp):
    """Lands the key whole under its name, over a key file this user may not write in place.

    A different key already on the volume is kept beside it, and its new name is returned.
    """
    dest = Path(data_dir, KEY_FILE)
    kept = None
    if dest.exists():
        if _same_key(dest, key_file):
            return None
        kept = Path(f"{dest}.before-restore-{stamp}")
    partial = dest.with_name(PARTIAL_PREFIX + KEY_FILE)
    shutil.copyfile(key_file, partial)
    partial.chmod(0o600)
    if kept:
        dest.rename(kept)
    os.replace(partial, dest)
    return kept.name if kept else None


def _give_to(owner, data_dir):
    if os.geteuid() != 0:
        return False
    uid, gid = owner
    os.chown(data_dir, uid, gid)
    for root, directories, files in os.walk(data_dir):
        for name in directories + files:
            os.chown(os.path.join(root, name), uid, gid, follow_symlinks=False)
    return True


def _reach_the_disk():
    """A server started on this would else confirm messages into files a power cut can still take."""
    os.sync()


def _ownership_warning(owner, data_dir):
    """The chown a non-root restore needs, or None when the files are already the server's."""
    if os.geteuid() == 0 or (os.geteuid(), os.getegid()) == tuple(owner):
        return None
    return (f"restored as uid {os.geteuid()}, so the files are not owned by the server user and "
            f"it may fail to open them. Run: sudo chown -R {owner[0]}:{owner[1]} {data_dir}")


def _open_elsewhere(database):
    """Whether another process has the database open, which a running server always does.

    Every connection in WAL mode keeps a shared lock on the file, and a server that crashed
    keeps none, so a WAL left by an unclean stop does not look like a running server.
    """
    if fcntl is None:
        return False
    try:
        handle = os.open(database, os.O_RDWR)
    except OSError:
        return False
    try:
        fcntl.lockf(handle, fcntl.LOCK_EX | fcntl.LOCK_NB, SQLITE_LOCK_LENGTH, SQLITE_LOCK_START)
    except OSError:
        return True
    finally:
        os.close(handle)
    return False


def _key_file_refusal(args):
    """Why the key file cannot be used, found before an encrypted backup's view is written into the data directory."""
    if args.data_key_file and not Path(args.data_key_file).is_file():
        return f"no key file at {args.data_key_file}"
    return restore_key.unreadable(args.data_key_file, args)


def _refusal(args, snapshot, database):
    if snapshot is None or not snapshot.is_file():
        return f"no database snapshot found under {args.backup_root}/db/"
    if database.exists() and not args.force:
        return (f"{database} already exists. Stop the server and restore into an empty data "
                "directory, or pass --force to move this database aside and replace it.")
    if database.exists() and _open_elsewhere(database):
        return (f"{database} is open in another process, so the server is still running and "
                "would keep writing to the database this moves aside. Run `docker compose down` "
                "first.")
    return None


def _backup_refusal(plan, allow_missing):
    """Why this backup cannot be restored; a damaged database is never restored, whatever was allowed."""
    if plan.integrity != "ok":
        return (f"the snapshot failed its integrity check ({plan.integrity}), so nothing was "
                "restored")
    if plan.gaps and not allow_missing:
        return (f"the backup lacks {plan.gaps} file(s) its database references, so nothing was "
                "restored. Pass --allow-missing-files to restore the database and every file "
                "the backup does hold.")
    return None


def _report_gaps(plan, restored):
    marker = "NOT RESTORED" if restored else "MISSING   "
    for name in plan.missing:
        print(f"  {marker}  {name}", file=sys.stderr)
    for reason in plan.malformed:
        print(f"  MALFORMED   {reason}", file=sys.stderr)


def _report_kept_and_gaps(plan):
    if plan.kept:
        print("not in the backup, so the copy already in the data directory was kept: "
              + ", ".join(plan.kept))
    if plan.gaps:
        print(f"{plan.gaps} file(s) the database references are in neither the backup nor "
              "the data directory:", file=sys.stderr)
        _report_gaps(plan, restored=True)


def _report_owner(owner, owned, data_dir):
    if owned:
        print(f"owner set to {owner[0]}:{owner[1]}")
        return
    warning = _ownership_warning(owner, data_dir)
    if warning:
        print(f"warning: {warning}", file=sys.stderr)


def _report_sessions(revoked, dead_bots):
    if revoked:
        print("every session was revoked: members sign in again")
    if dead_bots:
        print("these bots' tokens ended with their sessions and need new tokens in each bot's "
              "environment: " + ", ".join(dead_bots))


def _without_backup(args):
    """What `run` answers from the data directory alone, or None when a backup is needed."""
    if args.list:
        for copy in restore_pre_update.copies(args.data_dir):
            version = snapshot_info.describe(restore_pre_update.version(copy))
            print(f"{copy}  {version}, made before an update")
    else:
        copy = restore_pre_update.chosen(args)
        if copy:
            return _restore_copy(args, copy)
        for unclear in restore_pre_update.unclear(args):
            print(f"{unclear} is encrypted and at migration {restore_pre_update.version(unclear)}, so nobody "
                  "here can say whether it holds the one you named. If it is from before that "
                  f"update, take it with --db-snapshot {unclear}")
    if args.backup_root:
        return None
    if args.list:
        return 0
    print("the server made no copy that fits, and no --backup-root was given, so nothing was "
          "restored", file=sys.stderr)
    return 1


def run(args):
    second_place = None if args.list else restore_pre_update.second_place_refusal(args.data_dir)
    if second_place:
        print(second_place, file=sys.stderr)
        return 1
    answered = _without_backup(args)
    if answered is not None:
        return answered
    backup_root = Path(args.backup_root)
    refusal = None if args.list else _key_file_refusal(args)
    if refusal:
        print(refusal, file=sys.stderr)
        return 1
    which = _snapshots_to_open(args)
    if args.list or not backup_age.needs_view(backup_root, which, args.age_identity):
        if not args.list and not args.age_identity and backup_age.encrypted_modules(backup_root):
            print("sealed module data files were skipped: pass --age-identity to restore them")
        return _run(args, backup_root)
    try:
        with backup_age.plain_view(backup_root, args.age_identity, Path(args.data_dir), which) as view:
            return _run(backup_age.redirect(args, view), view)
    except backup_age.AgeError as error:
        print(f"{error}, so nothing was restored", file=sys.stderr)
        return 1


def _snapshots_to_open(args):
    if args.db_snapshot:
        return Path(args.db_snapshot)
    if args.before_migration:
        return "all"
    return "newest"


def _restore_copy(args, copy):
    """Puts back the database the server copied before an update; the files beside it never left."""
    data_dir = Path(args.data_dir)
    database = data_dir / "slimm.db"
    refusal = _refusal(args, copy, database)
    vetting = restore_key.Vetting(refusal) if refusal else restore_pre_update.vet(copy, args)
    if vetting.refusal:
        print(vetting.refusal, file=sys.stderr)
        return 1
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    partial = data_dir / ".slimm.db.restoring"
    _copy_whole(copy, partial)
    # The copy is for its owner alone; the database keeps the mode the backup service reads it with.
    partial.chmod(database.stat().st_mode & 0o777 if database.exists() else 0o644)
    moved = _move_aside(database, stamp)
    if moved:
        print(f"the database that was here is kept as {', '.join(moved)}")
    os.replace(partial, database)
    revoke = args.force if args.revoke_sessions is None else args.revoke_sessions
    dead_bots = restore_sessions.revoke_all(database) if revoke else []
    owned = _give_to(args.owner, data_dir)
    _reach_the_disk()
    version = snapshot_info.describe(restore_pre_update.version(copy))
    print(f"restored {copy.name}, made before an update, to {database} ({version}); "
          "messages and files were left as they are on disk")
    _report_owner(args.owner, owned, data_dir)
    _report_sessions(revoke, dead_bots)
    print("the database is as it was before that update: anything written since is gone, and any "
          "account deletions and password changes made since have to be done again")
    if vetting.note:
        print(vetting.note)
    if vetting.warning:
        print(f"warning: {vetting.warning}", file=sys.stderr)
    newer = restore_pre_update.newer_encrypted(args.backup_root, copy)
    if newer:
        print(f"note: {len(newer)} encrypted backup(s) are newer than this copy. --list with "
              "--age-identity shows which are from before the update and hold more; restore one "
              "with --db-snapshot")
    return 0


def _run(args, backup_root):
    data_dir = Path(args.data_dir)
    if args.list:
        _list(backup_root)
        return 0
    snapshot, wrong_snapshot = _choose_snapshot(args, backup_root)
    if wrong_snapshot:
        print(f"{wrong_snapshot}, so nothing was restored. The snapshots:", file=sys.stderr)
        _list(backup_root, sys.stderr)
        return 1
    database = data_dir / "slimm.db"
    refusal = _refusal(args, snapshot, database)
    if refusal:
        print(refusal, file=sys.stderr)
        return 1

    key_check = restore_key.vet(snapshot, args)
    if key_check.refusal:
        print(key_check.refusal, file=sys.stderr)
        return 1

    plan = restore_plan.build(snapshot, backup_root, data_dir)
    refusal = _backup_refusal(plan, args.allow_missing_files)
    if refusal:
        _report_gaps(plan, restored=False)
        print(refusal, file=sys.stderr)
        return 1

    data_dir.mkdir(parents=True, exist_ok=True)
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    partial = data_dir / ".slimm.db.restoring"
    _copy_whole(snapshot, partial)
    moved = _move_aside(database, stamp)
    if moved:
        print(f"the database that was here is kept as {', '.join(moved)}")
    os.replace(partial, database)
    media = _copy_media(plan)
    modules, moved_modules = _copy_modules(plan, data_dir / "modules", stamp)
    if args.data_key_file and restore_key.key_stays_outside(snapshot, args):
        if not args.key_in_environment:
            print(f"the database is encrypted, so the key was not put beside it: keep {args.data_key_file} "
                  f"outside {data_dir} and name it in SLIMM_DATA_KEY_FILE")
    elif args.data_key_file:
        kept_key = _place_key(args.data_key_file, data_dir, stamp)
        if kept_key:
            print(f"the data key that was here is kept as {kept_key}")
    revoke = args.force if args.revoke_sessions is None else args.revoke_sessions
    dead_bots = restore_sessions.revoke_all(database) if revoke else []
    owned = _give_to(args.owner, data_dir)
    _reach_the_disk()

    version = snapshot_info.describe(snapshot_info.schema_version(snapshot))
    print(f"restored {snapshot.name} to {database} ({version})")
    if args.before_migration:
        again = " ".join(f"--before-migration {number}" for number in args.before_migration)
        print("if the older server then names another number, run this again with that one added: "
              f"{again} --before-migration <number>")
    print(f"media files: {media} copied, {plan.in_place} already in place; "
          f"module data files: {modules} copied")
    _report_kept_and_gaps(plan)
    if moved:
        if restore_key.is_sealed(database):
            print("warning: that moved copy may hold the raw server identity seed from before it "
                  "was sealed, readable by anyone who can read the data volume. Delete it once "
                  "you no longer need it.", file=sys.stderr)
    if moved_modules:
        print(f"module data files that were here are kept in modules/ as {', '.join(moved_modules)}")
    _report_owner(args.owner, owned, data_dir)
    _report_sessions(revoke, dead_bots)
    print("the database is as of the snapshot: re-run any account deletions and password "
          "changes made since it was taken")
    if key_check.note:
        print(key_check.note)
    if key_check.warning:
        print(f"warning: {key_check.warning}", file=sys.stderr)
    if not (args.data_key_file or args.key_in_environment or (data_dir / KEY_FILE).is_file()):
        print(f"no {KEY_FILE} was restored: set SLIMM_DATA_KEY, or anything sealed under the old "
              "key stays closed: sealed attachments and pictures do not load, and members with "
              "two-factor on cannot sign in until an administrator clears their factor")
    return 0
