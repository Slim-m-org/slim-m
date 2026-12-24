# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Finds the copy the server made of its database before an update (crates/slimm-server/src/db/pre_update).

The copies lie in `pre-update/` inside the data directory, so going back needs no backup: only the
database is replaced, and every file beside it stays where it is.
"""
import re
from pathlib import Path

import backup_age
import snapshot_info

FOLDER = "pre-update"
_NAME = re.compile(r"slimm-step\d+-for\d+-(\d{8}T\d{6}Z)\.db")


def _taken(path):
    found = _NAME.fullmatch(Path(path).name)
    return found.group(1) if found else None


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
               if snapshot_info.holds_none(copy, args.before_migration)]
    if not fitting or _newer_backup(args.backup_root, fitting[-1], args.before_migration):
        return None
    return fitting[-1]


def newer_encrypted(backup_root, copy):
    """Encrypted backups taken after `copy`. Whether they are from before the update takes the identity to say."""
    if not backup_root:
        return []
    names = [snapshot.name for snapshot in backup_age.encrypted_snapshots(backup_root)]
    return [name for name in names if name.removeprefix("slimm-") > _taken(copy)]
