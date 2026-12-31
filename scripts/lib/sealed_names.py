# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Where a media file the server sealed at rest lives, read without the data key.

A sealed attachment, smaller file or kept original is named by an HMAC only the data key can
compute, so the server records each one in the `sealed_blobs` table: its stored
name, ciphertext size and ciphertext sha256. A key change sets the rows the new
key cannot open aside in `lost_sealed_blobs`, files kept; such content is found
there until it is sealed again. A file with no row in either is plain, under its
sha256 name. A fixed-name file (an avatar, a banner, a linked picture) keeps its
name when sealed and gains SEALED_SUFFIX: its profile_files row says which form
the server stored (profile_files.py), and without one whichever form is on disk
is the one to copy.

The backup, the restore and the drill read these, never the key: they copy and
verify ciphertext, and only the server ever opens it. A database from before the
table existed has no sealed files, so a missing table reads as empty.
"""
import re
from pathlib import Path

SEALED_SUFFIX = ".sealed"
SMALL_SUFFIX = ".small"

# A stored name is the hex of an HMAC-SHA256, then the content's suffix.
_STORED_NAME = re.compile(r"^[0-9a-f]{64}(\.orig|\.small)?$")


class SealedBlobs:
    """The sealed files of one database by (sha256 hex, suffix): its current row, else one set aside."""

    def __init__(self, conn):
        self._rows = {}
        self.set_aside = []
        self.malformed = []
        for sha, suffix, file in self._load(conn, "lost_sealed_blobs", "ORDER BY lost_at DESC, stored_name"):
            self.set_aside.append(file)
            self._rows.setdefault((sha, suffix), file)
        self._only_set_aside = set(self._rows)
        for sha, suffix, file in self._load(conn, "sealed_blobs", ""):
            self._rows[(sha, suffix)] = file
            self._only_set_aside.discard((sha, suffix))

    def _load(self, conn, table, order):
        """(sha256 hex, suffix, (name, size, sha256 hex)) of each well-formed row; a missing table is empty."""
        have = conn.execute(
            "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", (table,)
        ).fetchone()
        if not have:
            return []
        rows = conn.execute(
            f"SELECT sha256, suffix, stored_name, stored_size, stored_sha256 FROM {table} {order}"
        )
        found = []
        for sha, suffix, name, size, digest in rows.fetchall():
            if not (_STORED_NAME.fullmatch(str(name)) and str(name).endswith(str(suffix))):
                self.malformed.append(f"{table}.stored_name is not a stored name: {name!r}")
                continue
            if isinstance(sha, bytes) and isinstance(digest, bytes) and len(digest) == 32:
                found.append((sha.hex(), suffix, (name, size, digest.hex())))
        return found

    def content_file(self, digest, suffix, size, recorded=None):
        """(name, size, sha256 or None) of the file holding content `digest` with `suffix`.

        A sealed file is checked against its ciphertext digest; a plain attachment against its
        own name; any other plain file against the `recorded` digest, or by size alone without one.
        """
        sealed = self._rows.get((digest, suffix))
        if sealed:
            return sealed
        return digest + suffix, size, digest if suffix == "" else recorded

    def only_set_aside(self, digest, suffix):
        """Whether the content's only sealed copy was set aside, so a plain twin is the one the server reads."""
        return (digest, suffix) in self._only_set_aside


def fixed_on_disk(directory, name):
    """The name a fixed-name file has in `directory`: its sealed form when that is the one there."""
    sealed = name + SEALED_SUFFIX
    return sealed if Path(directory, sealed).is_file() else name


def both_forms(name):
    """A fixed name in either form, for keeping a mirror file whichever form it is in."""
    return (name, name + SEALED_SUFFIX)
