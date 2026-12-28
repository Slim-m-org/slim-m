# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Forgets the versions, and on request the mirror files, that no retained snapshot references.

Every backup run prunes versions/: a copy kept there for an older snapshot goes once no
retained snapshot records its sha256, so a file the server rewrites keeps one extra copy per
retained snapshot that recorded different bytes, not one per rewrite. With --prune-mirror the
attachments and avatars mirrors are pruned too, so deleted data leaves the backup: a deleted
file stays until the last snapshot that references it is pruned, so the snapshot window
(--keep) is the delay before an erasure reaches the backup disk.

An encrypted snapshot cannot be read without the offline identity, so each one is written with
a file list beside it naming the files it references: only names and digests the mirror itself
already shows. Nothing is removed unless the newest snapshot passes its integrity check and
every retained snapshot, or its file list, can be read. A file the newest snapshot names but
the mirror lacks does not block it, since pruning only removes files no retained snapshot names.
"""
import gzip
import json
import os
import sqlite3
from pathlib import Path

import backup_age
import backup_modules
import backup_side_files
import mirror_files
import restore_drill_lib
import sealed_database
import sealed_names
import snapshot_files

MIRRORED_DIRECTORIES = (backup_side_files.ATTACHMENTS, backup_side_files.AVATARS)
FILE_LIST_SUFFIX = ".files.json.gz"
MODULES = "modules"
# A file list with this entry names the module data files its snapshot expects; older lists cannot say.
MODULES_KNOWN = (MODULES, "", None)


class Refused(Exception):
    """Why nothing was pruned."""


def file_list_path(snapshot):
    return Path(f"{snapshot}{FILE_LIST_SUFFIX}")


def write_file_list(plain_snapshot, encrypted):
    """Lists what `plain_snapshot` references beside its encrypted copy; a snapshot that fails its check gets none."""
    if restore_drill_lib.check_integrity(plain_snapshot) != "ok":
        return
    files, twins, _ = snapshot_files.referenced_files(plain_snapshot)
    listed = [[directory, name, digest] for directory, name, _, digest in files + twins]
    listed += [list(MODULES_KNOWN)]
    listed += [[MODULES, name, None] for name in backup_modules.expected_module_files(plain_snapshot)]
    path = file_list_path(encrypted)
    partial = path.with_name(f".{path.name}.partial")
    try:
        with gzip.open(partial, "wt", encoding="utf-8") as out:
            json.dump(listed, out)
        os.replace(partial, path)
    finally:
        partial.unlink(missing_ok=True)


def _is_encrypted(snapshot):
    return snapshot.name.endswith(backup_age.SUFFIX)


def _references(snapshot):
    """(directory, name, sha256 or None) of every file `snapshot` references."""
    if _is_encrypted(snapshot):
        with gzip.open(file_list_path(snapshot), "rt", encoding="utf-8") as listed:
            return [tuple(entry) for entry in json.load(listed)]
    files, twins, _ = snapshot_files.referenced_files(snapshot)
    listed = [(directory, name, digest) for directory, name, _, digest in files + twins]
    listed.append(MODULES_KNOWN)
    return listed + [(MODULES, name, None) for name in backup_modules.expected_module_files(snapshot)]


def _referenced(snapshots):
    """The (directory, name) pairs and the version digests the snapshots reference."""
    names, digests = set(), set()
    for snapshot in snapshots:
        for directory, name, digest in _references(snapshot):
            forms = sealed_names.both_forms(name) if directory == backup_side_files.AVATARS else (name,)
            names.update((directory, form) for form in forms)
            digests.add(digest)
    return names, digests


def _check(snapshots):
    if not snapshots:
        raise Refused("there is no snapshot")
    newest = snapshots[-1]
    sound = (backup_age.problem_with(newest) is None if _is_encrypted(newest)
             else restore_drill_lib.check_integrity(newest) == "ok")
    if not sound:
        raise Refused("the newest snapshot failed its integrity check")
    unlisted = [s for s in snapshots if _is_encrypted(s) and not file_list_path(s).is_file()]
    if unlisted:
        raise Refused(f"{len(unlisted)} encrypted snapshot(s) have no file list beside them, as "
                      "backups before file lists wrote them; pruning resumes once --keep has "
                      "pruned those")


def prune(backup_root, snapshots, mirror=True, modules_dir=None):
    """Removes the versions, and with `mirror` the mirror files, nothing in `snapshots` names.

    With `modules_dir` as well, a mirrored module data file goes once its live file is gone and no
    snapshot expects it. Returns what went, or raises Refused and removes nothing.
    """
    snapshots = sorted(snapshots)
    _check(snapshots)
    try:
        names, digests = _referenced(snapshots)
        modules_known = all(MODULES_KNOWN[:2] in {entry[:2] for entry in _references(s)} for s in snapshots)
    except (sqlite3.Error, OSError, ValueError) as error:
        raise Refused(f"a snapshot or its file list could not be read: {error}") from error
    removed = []
    if mirror:
        for directory in MIRRORED_DIRECTORIES:
            wanted = {name for held_in, name in names if held_in == directory}
            removed += _remove(Path(backup_root, directory), wanted)
        if modules_known and modules_dir is not None and Path(modules_dir).is_dir():
            wanted = {name for held_in, name in names if held_in == MODULES}
            removed += _remove_modules(Path(backup_root, MODULES), Path(modules_dir), wanted)
    return removed + _remove(Path(backup_root, mirror_files.VERSIONS), digests)


def _remove_modules(mirrored, live, wanted):
    """Module copies (plain, sealed and its digest) whose live file is gone and no snapshot expects."""
    removed = []
    for path in sorted(mirrored.glob("*")):
        base = path.name.split(backup_age.SUFFIX)[0].removesuffix(sealed_database.DIGEST_SUFFIX)
        if not path.is_file() or base in wanted or Path(live, base).exists():
            continue
        if backup_modules.module_files_named(base):
            path.unlink(missing_ok=True)
            removed.append(f"{mirrored.name}/{path.name}")
    return removed


def _remove(directory, wanted):
    removed = []
    for path in sorted(directory.glob("*")):
        if path.is_file() and path.name not in wanted:
            path.unlink(missing_ok=True)
            removed.append(f"{directory.name}/{path.name}")
    return removed
