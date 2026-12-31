# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Every way the server names a file under its media root, and what backs each one up.

test_backup_covers_every_media_file.py reads crates/slimm-server/src/media and
fails when the server names a directory, a file or a picture column that is
not in these tables. Adding a kind of file means mirroring it in backup_lib.py
or backup_side_files.py first, then listing it here; a file that is rebuilt or
short-lived goes in a not-backed-up table with the reason.
"""
import backup_side_files as side

_SYNC_ATTACHMENTS = "backup_lib.sync_attachments"

MIRRORED_DIRECTORIES = {side.ATTACHMENTS, side.AVATARS}
NOT_BACKED_UP_DIRECTORIES = {
    "previews": "derived from the attachment and rebuilt on demand",
    "uploads": "resumable uploads in flight, which finish as attachments",
    "imports": "an export of Slack being copied, which its owner still has",
    "exports": "archives a member downloads and the server expires",
}

# (kind, expression) of each blob name, content by suffix and pictures by key -> its mirror.
MIRRORED_NAMES = {
    ("content", '""'): _SYNC_ATTACHMENTS,
    ("content", "ORIGINAL_SUFFIX"): "backup_side_files._kept_originals",
    ("content", "SMALL_SUFFIX"): _SYNC_ATTACHMENTS,
    ("content_kind", "Attachment"): _SYNC_ATTACHMENTS,
    ("content_kind", "Small"): _SYNC_ATTACHMENTS,
    ("content_kind", "Original"): "backup_side_files._kept_originals",
    ("write_profile", "user_id"): "backup_lib.sync_avatars",
    ("write_profile", "SPACE_BANNER_KEY"): "backup_side_files._space_files",
    ("write_profile", "SPACE_ICON_KEY"): "backup_side_files._space_files",
    ("write_profile", "&user_banner_key(user_id)"): "backup_side_files._user_banners",
    ("write_profile", "&call_tile_key(user_id)"): "backup_side_files._call_tile_pictures",
    ("write_profile", "&linked_key(provider, user_id)"): "backup_side_files._linked_pictures",
    ("write_profile", "&post_key(id)"): "backup_side_files._post_pictures",
}
_EXPORTS = "an export archive or section, which the server expires"
_PLACED = "the placement of a content name listed above, in whichever format it is stored"
NOT_BACKED_UP_NAMES = {
    ("attachments_dir", 'format!(".tmp-{}", Uuid::now_v7())'): "an upload still being written",
    ("attachments_dir", "name"): "remove_temp_file and remove_attachment_file, which delete a leftover",
    ("attachments_dir", "name.plain()"): "the plain copy set_aside_plain seals aside and removes",
    ("attachments_dir", "&aside"):
        "set_aside_plain's sealed copy of bytes that are not their row's content, kept for the operator",
    ("avatars_dir", "name"): "remove_profile_file, which only deletes an orphan the sweep found",
    ("content", "target.kind.suffix()"): _PLACED,
    ("content", "self.kind.suffix()"): _PLACED,
    ("content", "first"): "the form of an attachment its row names, listed above",
    ("content", "or"): "its other form, for a read while a smaller file takes its place",
    ("content", "form(is_small).suffix()"): "one of the two forms above, looked at to see which is there",
    ("content", "suffix"): "the plain twin of a sealed content name above, which the sweep removes",
    ("content", '&format!(".{}{bucket}", variant.tag())'): "a preview, rebuilt on demand",
    ("named", "key"): "the profile pictures listed under write_profile",
    ("named", '&format!("{id}{ARCHIVE_SUFFIX}")'): _EXPORTS,
    ("named", '&format!("{id}{PART_SUFFIX}")'): _EXPORTS,
    ("named", '&format!("{id}{suffix}")'): _EXPORTS,
    ("named", "&name"): _EXPORTS,
    ("named", "name"): _EXPORTS,
}

# Each `Media::write_*`, so a new one is noticed even when it reuses a known path builder.
WRITERS = {
    "write_attachment", "write_avatar", "write_user_banner", "write_space_banner",
    "write_space_icon", "write_linked_avatar", "write_original", "write_call_tile_picture",
    # blob_store::write_sync, which every whole-blob writer above goes through.
    "write_sync",
    # A data export's scratch section, which the server expires.
    "write_export_section",
}

# The server constants and literals the mirrored names are built from, and their copy here.
SERVER_CONSTANTS = {
    "SPACE_BANNER_KEY": side.SPACE_BANNER,
    "SPACE_ICON_KEY": side.SPACE_ICON,
    "ORIGINAL_SUFFIX": side.ORIGINAL_SUFFIX,
    "SMALL_SUFFIX": side.SMALL_SUFFIX,
}
# The server function that spells each prefixed name -> the prefix the backup expects.
SERVER_PREFIXES = {
    "user_banner_key": side.USER_BANNER_PREFIX,
    "call_tile_key": side.CALL_TILE_PREFIX,
    "linked_key": side.LINKED_PICTURE_PREFIX,
    "post_key": side.POST_PICTURE_PREFIX,
}

# The columns that say a picture file exists, as (table, column).
PICTURE_COLUMNS = {
    ("users", "avatar_updated_at"),
    ("users", "banner_updated_at"),
    ("users", "call_tile_picture_updated_at"),
    ("space_settings", "banner_updated_at"),
    ("space_settings", "icon_updated_at"),
    ("linked_accounts", "avatar_updated_at"),
}
