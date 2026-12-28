# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Finds the copy the server made of its database before an update (crates/slimm-server/src/db/pre_update).

The copies lie in `pre-update/` inside the data directory, so going back needs no backup: only the
database is replaced, and every file beside it stays where it is.

The copy of an encrypted database is encrypted too. Nothing here can open it, so its name says
which step it is at, and the server, which checks every page it reads, is the one to check it.
"""
import re
from pathlib import Path

import backup_age
import restore_drill_lib
import restore_key
import sealed_database
import snapshot_info

FOLDER = "pre-update"
_NAME = re.compile(r"slimm-step(\d+)-for\d+-(\d{8}T\d{6}Z)\.db")
# What a server whose commits go to a second place keeps beside its database (crates/log-copy/src/notes.rs).
_SECOND_PLACE = ("log-copy.json", "log-copy-disk")


def _taken(path):
    found = _NAME.fullmatch(Path(path).name)
    return found.group(2) if found else None


def version(copy):
    """The newest step of the copy, or None when it cannot be told."""
    if sealed_database.is_sealed(copy):
        found = _NAME.fullmatch(Path(copy).name)
        return int(found.group(1)) if found else None
    return snapshot_info.schema_version(copy)


def _holds_none(copy, migrations):
    """Of an encrypted copy only the newest step is known, so a lower number may be in it."""
    if sealed_database.is_sealed(copy):
        return all(migration > version(copy) for migration in migrations)
    return snapshot_info.holds_none(copy, migrations)


def unclear(args):
    """The encrypted copies of which nobody here can say whether they hold a migration asked about."""
    if not args.before_migration or args.db_snapshot:
        return []
    return [copy for copy in copies(args.data_dir)
            if sealed_database.is_sealed(copy) and not _holds_none(copy, args.before_migration)]


def second_place_refusal(data_dir):
    """Why no older database is put into this folder, a backup no more than a copy, or None."""
    notes = [name for name in _SECOND_PLACE if Path(data_dir, name).exists()]
    if not notes:
        return None
    return ("nothing was restored: every commit of this server goes to a second place as well "
            f"({notes[0]} says so), which would bring the newer state back over an older database. "
            "Go back with what runs that place, or restore into an empty folder for a server "
            "without one. Only if there is no second place any more, delete "
            f"{' and '.join(notes)} in {data_dir} and run this again")


def vet(copy, args):
    """The restore_key.Vetting of putting `copy` back."""
    if sealed_database.has_sealed_header(copy):
        return restore_key.vet_encrypted_copy(copy, args)
    integrity = restore_drill_lib.check_integrity(copy)
    if integrity != "ok":
        return restore_key.Vetting(
            f"the copy failed its integrity check ({integrity}), so nothing was restored")
    return restore_key.Vetting()


def copies(data_dir):
    """The finished copies, oldest first."""
    folder = Path(data_dir, FOLDER)
    found = [path for path in folder.glob("slimm-step*.db") if _taken(path)]
    return sorted(found, key=_taken)


def is_copy(path):
    return Path(path).parent.name == FOLDER and _taken(path) is not None


def _newer_backup(backup_root, copy, migrations):
    """Whether a backup taken after `copy` is also from before the update, so it holds more."""
    if not backup_root:
        return False
    for snapshot in Path(backup_root, "db").glob("slimm-*.db"):
        newer = snapshot.stem.removeprefix("slimm-") > _taken(copy)
        if newer and snapshot_info.holds_none(snapshot, migrations):
            return True
    return False


def chosen(args):
    """The copy this restore is to put back, or None when it restores a backup as usual."""
    if args.db_snapshot:
        named = Path(args.db_snapshot)
        return named if is_copy(named) and named.is_file() else None
    if not args.before_migration:
        return None
    fitting = [copy for copy in copies(args.data_dir)
               if _holds_none(copy, args.before_migration)]
    if not fitting or _newer_backup(args.backup_root, fitting[-1], args.before_migration):
        return None
    return fitting[-1]


def newer_encrypted(backup_root, copy):
    """Encrypted backups taken after `copy`. Whether they are from before the update takes the identity to say."""
    if not backup_root:
        return []
    names = [snapshot.name for snapshot in backup_age.encrypted_snapshots(backup_root)]
    return [name for name in names if name.removeprefix("slimm-") > _taken(copy)]
