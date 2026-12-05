# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What the server recorded about each profile picture file, from its `profile_files` table.

An avatar, a profile banner, a linked-account picture or the space banner and icon has a fixed
name and is replaced in place, so neither its name nor its shape tells a changed file from a
damaged one. The server records the file each is stored as (the fixed name, with SEALED_SUFFIX
once sealed), its size and its sha256, and the backup, the drill and the restore check a
picture against that the way they check an attachment. A picture with no row, from a server
older than the table or written before the sweep recorded it, keeps the old checks.
"""
import sealed_names


def has_table(conn):
    """Whether the database is from a server that records every picture it writes."""
    return conn.execute(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'profile_files'"
    ).fetchone() is not None


class ProfileFiles:
    def __init__(self, conn):
        self._rows = {}
        self.malformed = []
        if not has_table(conn):
            return
        rows = conn.execute("SELECT name, stored_name, stored_size, stored_sha256 FROM profile_files")
        for name, stored, size, digest in rows.fetchall():
            if stored not in sealed_names.both_forms(str(name)):
                self.malformed.append(f"profile_files.stored_name is not a form of {name!r}: {stored!r}")
                continue
            if isinstance(digest, bytes) and len(digest) == 32 and isinstance(size, int):
                self._rows[name] = (stored, size, digest.hex())

    def file(self, name):
        """(stored name, size, sha256) recorded for picture `name`, or (name, None, None) without a row."""
        return self._rows.get(name, (name, None, None))
