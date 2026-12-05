# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""How one media file a snapshot references is mirrored, found and checked, whatever kind it is.

Each file is (directory, name, size, sha256). A file the snapshot recorded a sha256 for (an
attachment, a sealed blob or kept original, a picture the server keeps a profile_files row for)
is copied in only when the copy hashes to it, so a damaged live file never replaces a good
mirror copy. The server rewrites some of these under the same name: content deleted and
uploaded again, or healed, is sealed with a new salt, and a picture is replaced in place. The
mirror keeps the copy the newest backup recorded under the file's name and moves the copy it
replaces into versions/, named by that copy's sha256, so each snapshot finds the bytes its own
digest names in either place. backup_prune_mirror.py removes a version no retained snapshot
records.

A file with no recorded digest (a picture from a server older than profile_files, or a plain
kept original) has one copy under its name, refreshed each run and checked by size and shape.
"""
import os
import shutil
from pathlib import Path

import atomic_copy
import file_digest
import path_guard
import sealed_format
import sealed_names

AVATARS = "avatars"
VERSIONS = "versions"
OK, MISSING, MISMATCH, MALFORMED = "ok", "missing", "mismatch", "malformed"


def new_tally(total, malformed=()):
    """What one backup run did with a group of files; every list holds directory/name labels."""
    return {"total": total, "copied": 0, "repaired": 0, "kept_older": 0, "already_present": 0,
            "missing_source": [], "malformed": list(malformed), "damaged_source": [],
            "mismatched": []}


def is_sealed_file(directory, name, digest):
    """A sealed picture keeps its name and gains a suffix; sealed content is named by an HMAC, not its sha256."""
    if directory == AVATARS:
        return name.endswith(sealed_names.SEALED_SUFFIX)
    return digest is not None and digest != name


def on_disk(directory_path, directory, name, digest):
    """The name a file has in `directory_path`: as recorded, or for an unrecorded picture whichever form is there."""
    if digest is None and directory == AVATARS:
        return sealed_names.fixed_on_disk(directory_path, name)
    return name


def is_present(path, size):
    if not path.is_file():
        return False
    actual = path.stat().st_size
    return actual == size if size is not None else actual > 0


def _sized(path, size):
    """An unrecorded file with a known size is left once there at that size; a picture is copied every run."""
    return size is not None and is_present(path, size)


def is_intact(path, size, digest):
    """Whether `path` holds the recorded bytes; the size goes first, as a short file needs no hashing."""
    try:
        if path.stat().st_size != size:
            return False
        return file_digest.sha256_of_file(path)[0] == digest
    except OSError:
        return False


def version_path(backup_root, digest):
    return path_guard.contained_path(Path(backup_root, VERSIONS), digest)


def find(backup_root, directory, name, size, digest):
    """The mirror copy holding the bytes a snapshot recorded for `name`, or None when neither place has them."""
    current = path_guard.contained_path(Path(backup_root, directory), name)
    if is_intact(current, size, digest):
        return current
    older = version_path(backup_root, digest)
    return older if is_intact(older, size, digest) else None


def sync(source_media_dir, backup_root, entry, tally):
    """Mirrors one file a snapshot references, counting what happened in `tally`."""
    directory, name, size, digest = entry
    source_dir, dest_dir = Path(source_media_dir, directory), Path(backup_root, directory)
    dest_dir.mkdir(parents=True, exist_ok=True)
    name = on_disk(source_dir, directory, name, digest)
    try:
        src = path_guard.contained_path(source_dir, name)
        dest = path_guard.contained_path(dest_dir, name)
        present = find(backup_root, directory, name, size, digest) if digest else _sized(dest, size)
    except path_guard.PathValidationError as error:
        tally["malformed"].append(str(error))
        return
    label = f"{directory}/{name}"
    if present:
        tally["already_present"] += 1
        return
    if not src.is_file():
        tally["missing_source"].append(label)
        return
    sealed = is_sealed_file(directory, name, digest)
    reason = sealed_format.problem(src) if sealed else None
    if reason:
        tally["damaged_source"].append(f"{label} {reason}")
        return
    if digest is None:
        atomic_copy.copy(src, dest)
        tally["copied"] += 1
    elif _install(src, backup_root, dest, (size, digest, sealed), tally):
        tally["copied"] += 1
    else:
        tally["mismatched"].append(label)


def _install(src, backup_root, dest, recorded, tally):
    """Copies `src` in as `dest` once a copy hashes to the recorded digest; the copy it replaces becomes a version.

    Two copies that both miss the digest leave the mirror as it was: the live file was rewritten
    after the snapshot, or is damaged.
    """
    size, digest, sealed = recorded
    partial = dest.with_name(f".{dest.name}.partial")
    try:
        if not any(_copied_intact(src, partial, size, digest) for _ in range(2)):
            return False
        _set_aside_current(dest, backup_root, digest, sealed, tally)
        os.replace(partial, dest)
        return True
    finally:
        partial.unlink(missing_ok=True)


def _copied_intact(src, partial, size, digest):
    shutil.copy2(src, partial)
    return is_intact(partial, size, digest)


def _set_aside_current(dest, backup_root, recorded, sealed, tally):
    """Moves the copy `dest` holds into versions/, unless it is damaged, so no snapshot that recorded it loses it."""
    if not dest.is_file():
        return
    if dest.name == recorded or (sealed and sealed_format.problem(dest)):
        tally["repaired"] += 1
        return
    older = version_path(backup_root, file_digest.sha256_of_file(dest)[0])
    older.parent.mkdir(exist_ok=True)
    os.replace(dest, older)
    tally["kept_older"] += 1


def check(backup_root, entry):
    """(OK, path) when the mirror holds the file, else (MISSING, None), (MISMATCH, (sha256, size)) or (MALFORMED, reason)."""
    directory, name, size, digest = entry
    stored = on_disk(Path(backup_root, directory), directory, name, digest)
    path = path_guard.contained_path(Path(backup_root, directory), stored)
    if digest is not None:
        found = find(backup_root, directory, stored, size, digest)
        if found:
            return OK, found
        held = next((p for p in (path, version_path(backup_root, digest)) if p.is_file()), None)
        return (MISMATCH, file_digest.sha256_of_file(held)) if held else (MISSING, None)
    if not is_present(path, size):
        return MISSING, None
    reason = sealed_format.problem(path) if is_sealed_file(directory, stored, None) else None
    return (MALFORMED, f"{directory}/{stored} {reason}") if reason else (OK, path)
