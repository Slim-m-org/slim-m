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

A mirror copy that already holds the recorded bytes is not copied again, but the live file is
still checked against the digest, so damage on the live volume is reported while the mirror
keeps the good copy.

A file with no recorded digest has one copy under its name. A plain kept original is left once
it is there at its size. A picture with no row is copied every run and checked by shape; once
the snapshot holds profile_files, a live picture that differs from the mirror copy never
replaces it, since without a digest or the key a change cannot be told from damage, and the
server records every picture it writes or can open whole.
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

# Each problem sync() reports is the tally list that collects it.
MISSING_SOURCE, MISMATCHED, DAMAGED_SOURCE = "missing_source", "mismatched", "damaged_source"
LIVE_DAMAGED, MALFORMED_ID, CHANGED = "live_damaged", "malformed", "changed"
PROBLEMS = (MISSING_SOURCE, MISMATCHED, DAMAGED_SOURCE, LIVE_DAMAGED, MALFORMED_ID, CHANGED)
# The problems that leave the mirror without the bytes the snapshot names.
GAPS = frozenset({MISSING_SOURCE, MISMATCHED, DAMAGED_SOURCE, MALFORMED_ID})


def new_tally(total, malformed=()):
    """What one backup run did with a group of files; every list holds directory/name labels."""
    tally = {"total": total, "copied": 0, "repaired": 0, "kept_older": 0, "already_present": 0}
    tally.update({problem: [] for problem in PROBLEMS})
    tally[MALFORMED_ID] = list(malformed)
    return tally


def record(tally, problem):
    """Adds a problem sync() returned to its list in `tally`."""
    if problem:
        tally[problem[0]].append(problem[1])


def is_sealed_file(directory, name, digest):
    """A sealed picture keeps its name and gains a suffix; sealed content is named by an HMAC, not its sha256."""
    if directory == AVATARS:
        return name.endswith(sealed_names.SEALED_SUFFIX)
    # A smaller file is named by neither, sealed or not, so its recorded digest judges it alone.
    return digest is not None and digest != name and not name.endswith(sealed_names.SMALL_SUFFIX)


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


def sync(source_media_dir, backup_root, entry, tally, ledger=True):
    """Mirrors one file a snapshot references, counting the copy in `tally`.

    Returns the problem as (tally list, text), or None. `ledger` says the snapshot holds
    profile_files, so a picture with no row there is one the server has not recorded yet.
    """
    directory, name, size, digest = entry
    source_dir, dest_dir = Path(source_media_dir, directory), Path(backup_root, directory)
    dest_dir.mkdir(parents=True, exist_ok=True)
    name = on_disk(source_dir, directory, name, digest)
    try:
        src = path_guard.contained_path(source_dir, name)
        dest = path_guard.contained_path(dest_dir, name)
        held = find(backup_root, directory, name, size, digest) if digest else None
    except path_guard.PathValidationError as error:
        return MALFORMED_ID, str(error)
    label = f"{directory}/{name}"
    sealed = is_sealed_file(directory, name, digest)
    if digest is None:
        return _sync_unrecorded(src, dest, backup_root, (label, size, sealed, ledger), tally)
    if held:
        tally["already_present"] += 1
        problem = _live_problem(src, size, digest, sealed)
        return (LIVE_DAMAGED, f"{label} {problem}") if problem else None
    if not src.is_file():
        return MISSING_SOURCE, label
    reason = sealed_format.problem(src) if sealed else None
    if reason:
        return DAMAGED_SOURCE, f"{label} {reason}"
    if _install(src, backup_root, dest, (size, digest, sealed), tally):
        tally["copied"] += 1
        return None
    return MISMATCHED, label


def _live_problem(src, size, digest, sealed):
    """Why the live file no longer holds the bytes the snapshot recorded, or None when it does."""
    try:
        actual = src.stat().st_size
        if actual != size:
            return f"has {actual} bytes on the live volume, not the {size} recorded"
        reason = sealed_format.problem(src) if sealed else None
        if reason:
            return reason
        if file_digest.sha256_of_file(src)[0] != digest:
            return "does not match the sha256 recorded for it"
    except FileNotFoundError:
        return "is missing from the live volume"
    except OSError as error:
        return f"cannot be read: {error.strerror or error}"
    return None


def _unrecorded_problem(src, size, sealed):
    """Why a live file with no recorded digest is damaged, judged by its size and shape; None when it looks whole."""
    reason = sealed_format.problem(src) if sealed else None
    if not reason and size is not None and src.stat().st_size != size:
        reason = f"has {src.stat().st_size} bytes on the live volume, not the {size} recorded"
    return reason


def _sync_unrecorded(src, dest, backup_root, facts, tally):
    """A file with no recorded digest: a picture with no profile_files row, or a plain kept original."""
    label, size, sealed, ledger = facts
    held = is_present(dest, size)
    if not src.is_file():
        return (LIVE_DAMAGED, f"{label} is missing from the live volume") if held else (MISSING_SOURCE, label)
    reason = _unrecorded_problem(src, size, sealed)
    if reason:
        return (LIVE_DAMAGED if held else DAMAGED_SOURCE), f"{label} {reason}"
    unreadable = held and _unreadable(dest)
    if held and not unreadable and (size is not None or _same_bytes(src, dest)):
        tally["already_present"] += 1
        return None
    if held and ledger and not unreadable and not (sealed and sealed_format.problem(dest)):
        return LIVE_DAMAGED, (f"{label} differs from the mirror copy and has no recorded sha256 "
                              "to tell a change from damage, so the mirror keeps its copy")
    _set_aside_current(dest, backup_root, None, sealed, tally)
    atomic_copy.copy(src, dest)
    tally["copied"] += 1
    return None


def _unreadable(path):
    """Whether the copy at `path` cannot be read at all, which makes it damaged and safe to replace."""
    try:
        with path.open("rb") as handle:
            handle.read(1)
    except OSError:
        return True
    return False


def _same_bytes(first, second):
    """Read in full every time: bit rot changes neither a file's size nor its mtime."""
    if first.stat().st_size != second.stat().st_size:
        return False
    return file_digest.sha256_of_file(first)[0] == file_digest.sha256_of_file(second)[0]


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
    if dest.name == recorded or (sealed and sealed_format.problem(dest)) or _unreadable(dest):
        tally["repaired"] += 1
        return
    try:
        older = version_path(backup_root, file_digest.sha256_of_file(dest)[0])
    except OSError:
        tally["repaired"] += 1
        return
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
