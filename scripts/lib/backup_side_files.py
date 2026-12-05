# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The media files that are neither an attachment nor a user's own avatar.

The server keeps five more kinds of file beside those two, each announced by
a column in the database: the space banner and icon, a member's profile
banner, the picture of a linked account, and the original kept beside a
compressed photo. backup_lib.py mirrors them and restore_drill_lib.py checks
them through this module, so the two can never disagree about what exists.

A column an older server has not created yet is skipped, never an error: the
scripts in a checkout can be newer than the image the deployment runs.
"""
import re
from pathlib import Path

import atomic_copy
import file_digest
import path_guard
import sealed_format
import sealed_names
import sqlite_read_only

AVATARS = "avatars"
ATTACHMENTS = "attachments"
ORIGINAL_SUFFIX = ".orig"
SPACE_BANNER, SPACE_ICON = "space-banner", "space-icon"
USER_BANNER_PREFIX, LINKED_PICTURE_PREFIX = "banner-", "link-"

# The provider names the server accepts, so a stray value never becomes a file name.
_PROVIDER = re.compile(r"^[a-z]{1,16}$")
_STORED_NAME = re.compile(r"^[0-9a-f]{64}(\.orig)?$")


def _columns(conn, table):
    return {row[1] for row in conn.execute(f"PRAGMA table_info({table})")}


def _space_files(conn):
    have = _columns(conn, "space_settings")
    for column, name in (("banner_updated_at", SPACE_BANNER), ("icon_updated_at", SPACE_ICON)):
        if column not in have:
            continue
        row = conn.execute(f"SELECT {column} FROM space_settings WHERE id = 1").fetchone()
        if row and row[0] is not None:
            yield AVATARS, lambda name=name: (name, None, None)


def _user_banners(conn):
    if "banner_updated_at" not in _columns(conn, "users"):
        return
    rows = conn.execute(
        "SELECT id FROM users WHERE banner_updated_at IS NOT NULL AND deleted_at IS NULL"
    )
    for (blob,) in rows.fetchall():
        yield AVATARS, lambda blob=blob: (USER_BANNER_PREFIX + path_guard.avatar_uuid(blob), None, None)


def _linked_picture_name(provider, blob):
    if not isinstance(provider, str) or not _PROVIDER.fullmatch(provider):
        raise path_guard.PathValidationError(
            f"linked_accounts.provider is not a provider name: {provider!r}"
        )
    return f"{LINKED_PICTURE_PREFIX}{provider}-{path_guard.avatar_uuid(blob)}"


def _linked_pictures(conn):
    if "avatar_updated_at" not in _columns(conn, "linked_accounts"):
        return
    rows = conn.execute(
        "SELECT provider, user_id FROM linked_accounts WHERE avatar_updated_at IS NOT NULL"
    )
    for provider, blob in rows.fetchall():
        yield AVATARS, lambda p=provider, b=blob: (_linked_picture_name(p, b), None, None)


def _kept_originals(conn, sealed):
    if "original_size" not in _columns(conn, "attachments"):
        return
    rows = conn.execute("SELECT sha256, original_size FROM attachments WHERE original_size > 0")
    for blob, size in rows.fetchall():
        yield ATTACHMENTS, lambda blob=blob, size=size: sealed.content_file(
            path_guard.sha256_hex(blob), ORIGINAL_SUFFIX, size)


def _set_aside_blobs(conn):
    """The ciphertext a key change set aside in `lost_sealed_blobs`, kept as opaque files by stored name."""
    have = conn.execute(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'lost_sealed_blobs'"
    ).fetchone()
    if not have:
        return
    rows = conn.execute(
        "SELECT stored_name, stored_size, stored_sha256 FROM lost_sealed_blobs"
    ).fetchall()
    for name, size, digest in rows:
        yield ATTACHMENTS, lambda n=name, z=size, d=digest: _set_aside_file(n, z, d)


def _set_aside_file(name, size, digest):
    if not _STORED_NAME.fullmatch(str(name)):
        raise path_guard.PathValidationError(
            f"lost_sealed_blobs.stored_name is not a stored name: {name!r}"
        )
    return name, size, digest.hex() if isinstance(digest, bytes) else None


def expected_files(db_path):
    """Every side file the database says exists, as (directory, name, size or None, sha256 or None).

    A kept original that was sealed is named and sized as stored. A fixed name is given as the
    server spells it; whether it is on disk sealed is read where it is copied or checked, with
    sealed_names.fixed_on_disk. Returns them with the reasons for any row that could not be
    turned into a file name.
    """
    conn = sqlite_read_only.connect(db_path)
    found, malformed = [], []
    try:
        sealed = sealed_names.SealedBlobs(conn)
        malformed.extend(sealed.malformed)
        kinds = (_space_files(conn), _user_banners(conn), _linked_pictures(conn),
                 _kept_originals(conn, sealed), _set_aside_blobs(conn))
        for kind in kinds:
            for directory, resolve in kind:
                try:
                    found.append((directory, *resolve()))
                except path_guard.PathValidationError as error:
                    malformed.append(str(error))
    finally:
        conn.close()
    return found, malformed


def on_disk(directory_path, directory, name):
    """The name a side file has in `directory_path`, sealed or not."""
    return sealed_names.fixed_on_disk(directory_path, name) if directory == AVATARS else name


def is_present(path, size):
    if not path.is_file():
        return False
    actual = path.stat().st_size
    return actual == size if size is not None else actual > 0


def sync(snapshot_db, source_media_dir, mirror_dir):
    """Copies each side file into the mirror; a kept original already there at its size is left."""
    expected, malformed = expected_files(snapshot_db)
    copied, already_present, missing_source, damaged_source = 0, 0, [], []
    for directory, name, size, _ in expected:
        dest_dir = Path(mirror_dir, directory)
        dest_dir.mkdir(parents=True, exist_ok=True)
        name = on_disk(Path(source_media_dir, directory), directory, name)
        try:
            src = path_guard.contained_path(Path(source_media_dir, directory), name)
            dest = path_guard.contained_path(dest_dir, name)
        except path_guard.PathValidationError as error:
            malformed.append(str(error))
            continue
        if size is not None and is_present(dest, size):
            already_present += 1
            continue
        if not src.is_file():
            missing_source.append(f"{directory}/{name}")
            continue
        reason = sealed_format.problem(src) if name.endswith(sealed_names.SEALED_SUFFIX) else None
        if reason:
            damaged_source.append(f"{directory}/{name} {reason}")
            continue
        atomic_copy.copy(src, dest)
        copied += 1
    return {
        "total": len(expected),
        "copied": copied,
        "already_present": already_present,
        "missing_source": missing_source,
        "malformed": malformed,
        "damaged_source": damaged_source,
    }


def check(restored_db, mirror_dir):
    """Which side files the mirror holds, by existence and, for a kept original, its size."""
    expected, malformed = expected_files(restored_db)
    missing, verified = [], 0
    for directory, name, size, digest in expected:
        try:
            stored = on_disk(Path(mirror_dir, directory), directory, name)
            path = path_guard.contained_path(Path(mirror_dir, directory), stored)
        except path_guard.PathValidationError as error:
            malformed.append(str(error))
            continue
        if not is_present(path, size):
            missing.append(f"{directory}/{name}")
        elif digest and file_digest.sha256_of_file(path)[0] != digest:
            malformed.append(f"{directory}/{stored} does not match its recorded sha256")
        elif stored.endswith(sealed_names.SEALED_SUFFIX) and sealed_format.problem(path):
            malformed.append(f"{directory}/{stored} {sealed_format.problem(path)}")
        else:
            verified += 1
    return {
        "total": len(expected),
        "verified": verified,
        "missing": missing,
        "malformed": malformed,
    }
