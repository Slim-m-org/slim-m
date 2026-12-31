# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Every media file a snapshot references, as (directory, name, size or None, sha256 or None).

A sealed attachment is named, sized and digested as stored, a plain one by its own sha256 unless
a smaller file took its place, which has a recorded one, and
a picture as its profile_files row records it; backup_side_files.py adds the banners, icons,
linked pictures, kept originals and set-aside ciphertext. The backup, the drill, the restore
and the mirror prune all read the files from here, so they agree on what a snapshot needs.
"""
import backup_side_files
import path_guard
import profile_files
import sealed_names
import sqlite_read_only

ATTACHMENTS, AVATARS = "attachments", "avatars"


def _stored_attachments(conn):
    """(sha256, suffix, size, digest or None) of each attachment row; full_size says a smaller file
    took its place, which has a digest of its own."""
    have = {row[1] for row in conn.execute("PRAGMA table_info(attachments)")}
    small = "full_size, small_sha256" if "full_size" in have else "0, NULL"
    rows = conn.execute(f"SELECT sha256, size, {small} FROM attachments").fetchall()
    return [(blob, backup_side_files.SMALL_SUFFIX if full else "", size,
             path_guard.sha256_hex(digest) if digest else None) for blob, size, full, digest in rows]


def attachment_files(conn):
    """(files, malformed): the file of each attachment row, and why a row named none."""
    sealed = sealed_names.SealedBlobs(conn)
    files, malformed = [], list(sealed.malformed)
    for blob, suffix, size, small in _stored_attachments(conn):
        try:
            files.append((ATTACHMENTS, *sealed.content_file(path_guard.sha256_hex(blob), suffix, size, small)))
        except path_guard.PathValidationError as error:
            malformed.append(str(error))
    return files, malformed


def plain_twins(conn):
    """The plain copy of each attachment whose only sealed copy a key change set aside.

    The server reads such a twin while it is on disk and seals it under the new key on its next
    sweep, so a backup taken in between mirrors the twin the live volume has, and a restore puts
    back the twin the mirror holds; neither is missing when the twin is gone.
    """
    sealed = sealed_names.SealedBlobs(conn)
    twins = []
    for blob, suffix, size, small in _stored_attachments(conn):
        try:
            digest = path_guard.sha256_hex(blob)
        except path_guard.PathValidationError:
            continue
        if sealed.only_set_aside(digest, suffix):
            twins.append((ATTACHMENTS, digest + suffix, size, small if suffix else digest))
    return twins


def avatar_files(conn):
    """(files with their owner's username, malformed) for every live account with an avatar."""
    profiles = profile_files.ProfileFiles(conn)
    rows = conn.execute(
        "SELECT id, username FROM users WHERE avatar_updated_at IS NOT NULL AND deleted_at IS NULL"
    ).fetchall()
    files, malformed = [], []
    for blob, username in rows:
        try:
            files.append(((AVATARS, *profiles.file(path_guard.avatar_uuid(blob))), username))
        except path_guard.PathValidationError as error:
            malformed.append(str(error))
    return files, malformed


def referenced_files(snapshot):
    """(files, plain twins, malformed): every file `snapshot` needs, each once, the plain twins it
    takes when the mirror has them, and the rows that name no file."""
    conn = sqlite_read_only.connect(snapshot)
    try:
        attachments, malformed = attachment_files(conn)
        avatars, bad_avatars = avatar_files(conn)
        twins = plain_twins(conn)
    finally:
        conn.close()
    side_files, bad_side_files = backup_side_files.expected_files(snapshot)
    files = attachments + [entry for entry, _ in avatars] + side_files
    malformed = list(dict.fromkeys(malformed + bad_avatars + bad_side_files))
    return list(dict.fromkeys(files)), twins, malformed
