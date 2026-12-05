# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Forgets mirror files that no retained snapshot references, so deleted data leaves the backup.

A deleted file stays in the mirror until the last snapshot that references it is pruned, so
the snapshot window (--keep) is the delay before an erasure reaches the backup disk. A copy
kept in versions/ goes once no retained snapshot records its sha256. Nothing is removed
unless the newest snapshot passes its integrity check and every retained snapshot can be
read. A file the newest snapshot names but the mirror lacks does not block it,
since pruning only removes files no retained snapshot names.
"""
import sqlite3
from pathlib import Path

import backup_side_files
import mirror_files
import restore_drill_lib
import sealed_names
import snapshot_files

MIRRORED_DIRECTORIES = (backup_side_files.ATTACHMENTS, backup_side_files.AVATARS)


def _referenced(snapshots):
    """The (directory, name) pairs and the version digests the snapshots reference."""
    names, digests = set(), set()
    for snapshot in snapshots:
        files, twins, _ = snapshot_files.referenced_files(snapshot)
        for directory, name, _, digest in files + twins:
            forms = sealed_names.both_forms(name) if directory == backup_side_files.AVATARS else (name,)
            names.update((directory, form) for form in forms)
            digests.add(digest)
    return names, digests


def prune(backup_root, snapshots):
    """Removes the mirror files nothing in `snapshots` names; returns them, or None when it refused."""
    snapshots = sorted(snapshots)
    if not snapshots or restore_drill_lib.check_integrity(snapshots[-1]) != "ok":
        return None
    try:
        names, digests = _referenced(snapshots)
    except (sqlite3.Error, OSError):
        return None
    removed = []
    for directory in MIRRORED_DIRECTORIES:
        wanted = {name for held_in, name in names if held_in == directory}
        removed += _remove(Path(backup_root, directory), wanted)
    return removed + _remove(Path(backup_root, mirror_files.VERSIONS), digests)


def _remove(directory, wanted):
    removed = []
    for path in sorted(directory.glob("*")):
        if path.is_file() and path.name not in wanted:
            path.unlink(missing_ok=True)
            removed.append(f"{directory.name}/{path.name}")
    return removed
