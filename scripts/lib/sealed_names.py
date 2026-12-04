# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Where a media file the server sealed at rest lives, read without the data key.

A sealed attachment or kept original is named by an HMAC only the data key can
compute, so the server records each one in the `sealed_blobs` table: its stored
name, ciphertext size and ciphertext sha256. A file with no row there is plain,
under its sha256 name. A fixed-name file (an avatar, a banner, a linked picture)
keeps its name when sealed and gains SEALED_SUFFIX, so whichever form is on disk
is the one to copy.

The backup, the restore and the drill read these, never the key: they copy and
verify ciphertext, and only the server ever opens it. A database from before the
table existed has no sealed files, so a missing table reads as empty.
"""
import re
from pathlib import Path

SEALED_SUFFIX = ".sealed"

# A stored name is the hex of an HMAC-SHA256, then the content's suffix.
_STORED_NAME = re.compile(r"^[0-9a-f]{64}(\.orig)?$")


class SealedBlobs:
    """The `sealed_blobs` rows of one database, by (sha256 hex, suffix)."""

    def __init__(self, conn):
        self._rows = {}
        self.malformed = []
        have = conn.execute(
            "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'sealed_blobs'"
        ).fetchone()
        if not have:
            return
        rows = conn.execute(
            "SELECT sha256, suffix, stored_name, stored_size, stored_sha256 FROM sealed_blobs"
        )
        for sha, suffix, name, size, digest in rows.fetchall():
            if not (_STORED_NAME.fullmatch(str(name)) and str(name).endswith(suffix)):
                self.malformed.append(f"sealed_blobs.stored_name is not a stored name: {name!r}")
                continue
            if isinstance(sha, bytes) and isinstance(digest, bytes):
                self._rows[(sha.hex(), suffix)] = (name, size, digest.hex())

    def content_file(self, digest, suffix, size):
        """(name, size, sha256 or None) of the file holding content `digest` with `suffix`.

        A sealed file is checked against its ciphertext digest; a plain attachment against its
        own name; a plain kept original, which is not named by its own digest, by size alone.
        """
        sealed = self._rows.get((digest, suffix))
        if sealed:
            return sealed
        return digest + suffix, size, digest if suffix == "" else None

    def is_sealed(self, digest, suffix):
        return (digest, suffix) in self._rows

    def __len__(self):
        return len(self._rows)


def fixed_on_disk(directory, name):
    """The name a fixed-name file has in `directory`: its sealed form when that is the one there."""
    sealed = name + SEALED_SUFFIX
    return sealed if Path(directory, sealed).is_file() else name


def both_forms(name):
    """A fixed name in either form, for keeping a mirror file whichever form it is in."""
    return (name, name + SEALED_SUFFIX)
