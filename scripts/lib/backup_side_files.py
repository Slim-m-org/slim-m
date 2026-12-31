# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The media files that are neither an attachment nor a user's own avatar.

The server keeps seven more kinds of file beside those two, each announced by
the database: the space banner and icon, a member's profile banner, the picture
of their own for their call tile, the picture of a linked account, the picture of a copied webhook post, and the original kept
beside a compressed photo. backup_lib.py mirrors them and restore_drill_lib.py checks
them through this module, so the two can never disagree about what exists, and
mirror_files.py does the copying and checking for every kind of file alike.

A column or table an older server has not created yet is skipped, never an error: the
scripts in a checkout can be newer than the image the deployment runs.
"""
import re

import mirror_files
import path_guard
import profile_files
import sealed_names
import sqlite_read_only

AVATARS = "avatars"
ATTACHMENTS = "attachments"
ORIGINAL_SUFFIX = ".orig"
SMALL_SUFFIX = sealed_names.SMALL_SUFFIX
SPACE_BANNER, SPACE_ICON = "space-banner", "space-icon"
USER_BANNER_PREFIX, LINKED_PICTURE_PREFIX, POST_PICTURE_PREFIX = "banner-", "link-", "post-"
CALL_TILE_PREFIX = "call-tile-"

# The provider names the server accepts, so a stray value never becomes a file name.
_PROVIDER = re.compile(r"^[a-z]{1,16}$")


def _columns(conn, table):
    return {row[1] for row in conn.execute(f"PRAGMA table_info({table})")}


def _space_files(conn, profiles):
    have = _columns(conn, "space_settings")
    for column, name in (("banner_updated_at", SPACE_BANNER), ("icon_updated_at", SPACE_ICON)):
        if column not in have:
            continue
        row = conn.execute(f"SELECT {column} FROM space_settings WHERE id = 1").fetchone()
        if row and row[0] is not None:
            yield AVATARS, lambda name=name: profiles.file(name)


def _user_pictures(conn, profiles, column, prefix):
    """The files under `prefix` of every account whose `column` says it has one."""
    if column not in _columns(conn, "users"):
        return
    rows = conn.execute(f"SELECT id FROM users WHERE {column} IS NOT NULL AND deleted_at IS NULL")
    for (blob,) in rows.fetchall():
        yield AVATARS, lambda blob=blob: profiles.file(prefix + path_guard.avatar_uuid(blob))


def _user_banners(conn, profiles):
    return _user_pictures(conn, profiles, "banner_updated_at", USER_BANNER_PREFIX)


def _call_tile_pictures(conn, profiles):
    return _user_pictures(conn, profiles, "call_tile_picture_updated_at", CALL_TILE_PREFIX)


def _linked_picture_name(provider, blob):
    if not isinstance(provider, str) or not _PROVIDER.fullmatch(provider):
        raise path_guard.PathValidationError(
            f"linked_accounts.provider is not a provider name: {provider!r}"
        )
    return f"{LINKED_PICTURE_PREFIX}{provider}-{path_guard.avatar_uuid(blob)}"


def _linked_pictures(conn, profiles):
    if "avatar_updated_at" not in _columns(conn, "linked_accounts"):
        return
    rows = conn.execute(
        "SELECT provider, user_id FROM linked_accounts WHERE avatar_updated_at IS NOT NULL"
    )
    for provider, blob in rows.fetchall():
        yield AVATARS, lambda p=provider, b=blob: profiles.file(_linked_picture_name(p, b))


def _post_pictures(conn, profiles):
    if "id" not in _columns(conn, "discord_post_pictures"):
        return
    for (blob,) in conn.execute("SELECT id FROM discord_post_pictures").fetchall():
        yield AVATARS, lambda blob=blob: profiles.file(POST_PICTURE_PREFIX + path_guard.avatar_uuid(blob))


def _kept_originals(conn, sealed):
    if "original_size" not in _columns(conn, "attachments"):
        return
    rows = conn.execute("SELECT sha256, original_size FROM attachments WHERE original_size > 0")
    for blob, size in rows.fetchall():
        yield ATTACHMENTS, lambda blob=blob, size=size: sealed.content_file(
            path_guard.sha256_hex(blob), ORIGINAL_SUFFIX, size)


def _set_aside_blobs(sealed):
    """The ciphertext a key change set aside in `lost_sealed_blobs`, kept as opaque files by stored name."""
    for file in sealed.set_aside:
        yield ATTACHMENTS, lambda file=file: file


def expected_files(db_path):
    """Every side file the database says exists, as (directory, name, size or None, sha256 or None).

    A sealed kept original and a picture with a profile_files row are named, sized and digested
    as stored. A picture with no row is given as the server spells it, and whether it is on disk
    sealed is read where it is copied or checked (mirror_files.on_disk). Returns them with the
    reasons for any row that could not be turned into a file name; a malformed sealed_blobs row
    is reported with the attachments (snapshot_files.attachment_files).
    """
    conn = sqlite_read_only.connect(db_path)
    found, malformed = [], []
    try:
        sealed, profiles = sealed_names.SealedBlobs(conn), profile_files.ProfileFiles(conn)
        malformed.extend(profiles.malformed)
        kinds = (_space_files(conn, profiles), _user_banners(conn, profiles),
                 _call_tile_pictures(conn, profiles),
                 _linked_pictures(conn, profiles), _post_pictures(conn, profiles),
                 _kept_originals(conn, sealed),
                 _set_aside_blobs(sealed))
        for kind in kinds:
            for directory, resolve in kind:
                try:
                    found.append((directory, *resolve()))
                except path_guard.PathValidationError as error:
                    malformed.append(str(error))
    finally:
        conn.close()
    return found, malformed


def sync(snapshot_db, source_media_dir, mirror_dir):
    """Copies each side file into the mirror the way mirror_files.sync copies any file."""
    expected, malformed = expected_files(snapshot_db)
    conn = sqlite_read_only.connect(snapshot_db)
    try:
        ledger = profile_files.has_table(conn)
    finally:
        conn.close()
    tally = mirror_files.new_tally(len(expected), malformed)
    for entry in expected:
        mirror_files.record(tally, mirror_files.sync(source_media_dir, mirror_dir, entry, tally, ledger))
    return tally


def check(restored_db, mirror_dir):
    """Which side files the mirror holds: by recorded digest, else by size and shape."""
    expected, malformed = expected_files(restored_db)
    missing, verified = [], 0
    for entry in expected:
        label = f"{entry[0]}/{entry[1]}"
        try:
            status, detail = mirror_files.check(mirror_dir, entry)
        except path_guard.PathValidationError as error:
            malformed.append(str(error))
            continue
        if status == mirror_files.OK:
            verified += 1
        elif status == mirror_files.MISSING:
            missing.append(label)
        elif status == mirror_files.MISMATCH:
            malformed.append(f"{label} does not match its recorded sha256")
        else:
            malformed.append(detail)
    return {
        "total": len(expected),
        "verified": verified,
        "missing": missing,
        "malformed": malformed,
    }
