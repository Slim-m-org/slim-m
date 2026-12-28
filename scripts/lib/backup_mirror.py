# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Mirrors every media file a snapshot references, so the snapshot kept names nothing the mirror lacks.

The snapshot is taken first and the files are copied after it, while the live server keeps
working: a picture is replaced in place, a file is deleted, or deleted and uploaded again under
a new salt. A file that does not match is looked up in a fresh snapshot. When its row changed,
the fresh snapshot replaces this one and only what it adds is copied. When its row is the same,
the problem is real: a file damaged on disk, or a row with no file. After MAX_PASSES snapshots
the last one is kept and what still changed under it is reported as changed during the backup.

Pictures go first, since they change in place and the attachment pass can take long.
"""
import sqlite3
from pathlib import Path

import backup_side_files
import mirror_files
import profile_files
import snapshot_files
import sealed_database
import sqlite_read_only

ATTACHMENTS, AVATARS, SIDE_FILES = "attachments", "avatars", "side_files"
ORDER = (AVATARS, SIDE_FILES, ATTACHMENTS)
MAX_PASSES = 3


class Listing:
    """Every file one snapshot references, by group, with the rows that named none."""

    def __init__(self, snapshot):
        conn = sqlite_read_only.connect(snapshot)
        try:
            attachments, bad_attachments = snapshot_files.attachment_files(conn)
            avatars, bad_avatars = snapshot_files.avatar_files(conn)
            self.twins = snapshot_files.plain_twins(conn)
            self.ledger = profile_files.has_table(conn)
        finally:
            conn.close()
        side_files, bad_side_files = backup_side_files.expected_files(snapshot)
        self.groups = {
            AVATARS: ([entry for entry, _ in avatars], bad_avatars),
            SIDE_FILES: (side_files, bad_side_files),
            ATTACHMENTS: (attachments, bad_attachments),
        }

    def files(self, group):
        """The group's files; plain twins ride with the attachments."""
        files = self.groups[group][0]
        return files + self.twins if group == ATTACHMENTS else files

    def entries(self):
        return {entry for group in ORDER for entry in self.files(group)}


class _Mirror:
    """One run's copies: each file's problem, kept across snapshots so an unchanged file is copied once."""

    def __init__(self, media_dir, backup_root):
        self.media_dir, self.backup_root = media_dir, backup_root
        self.problems = {}
        self.changed = set()
        self.tallies = {group: mirror_files.new_tally(0) for group in ORDER}

    def sync(self, listing, groups=ORDER):
        twins = set(listing.twins)
        for group in groups:
            for entry in listing.files(group):
                if entry in self.problems or (entry in twins and not self._live(entry)):
                    continue
                self.problems[entry] = mirror_files.sync(
                    self.media_dir, self.backup_root, entry, self.tallies[group], listing.ledger)

    def _live(self, entry):
        """Whether the live volume has the file; a plain twin is mirrored only while it is there."""
        return Path(self.media_dir, entry[0], entry[1]).is_file()

    def troubled(self, listing, confirmed):
        return {entry for entry in listing.entries() if self.problems.get(entry) and entry not in confirmed}

    def tallies_for(self, listing):
        """Each group's tally for the snapshot kept; a file two groups share is reported once."""
        reported = set()
        for group in ORDER:
            files, malformed = listing.groups[group]
            tally = self.tallies[group]
            tally.update({problem: [] for problem in mirror_files.PROBLEMS})
            tally["total"], tally[mirror_files.MALFORMED_ID] = len(files) + len(malformed), list(malformed)
            for entry in listing.files(group):
                problem = self.problems.get(entry)
                if problem and entry not in reported:
                    reported.add(entry)
                    self._report(tally, entry, problem)
        return self.tallies

    def _report(self, tally, entry, problem):
        if entry not in self.changed:
            mirror_files.record(tally, problem)
        elif problem[0] in mirror_files.GAPS:
            tally[mirror_files.CHANGED].append(f"{entry[0]}/{entry[1]}")


def mirror(snapshot, media_dir, backup_root, retake):
    """Mirrors what `snapshot` references, retaking it with `retake(path)` while files change under it.

    Returns each group's tally for the snapshot left at `snapshot`.
    """
    snapshot = Path(snapshot)
    run, listing, confirmed = _Mirror(media_dir, backup_root), Listing(snapshot), set()
    fresh = snapshot.with_name(f".{snapshot.name}.second-look")
    try:
        for attempt in range(1, MAX_PASSES + 1):
            run.sync(listing)
            troubled = run.troubled(listing, confirmed)
            newer = _retaken(fresh, retake) if troubled else None
            if newer is None:
                break
            raced = troubled - newer.entries()
            confirmed |= troubled - raced
            if raced and attempt == MAX_PASSES:
                run.changed = raced
            if not raced or attempt == MAX_PASSES:
                break
            sealed_database.move(fresh, snapshot)
            listing = newer
    finally:
        sealed_database.remove(fresh)
    return run.tallies_for(listing)


def _retaken(fresh, retake):
    """A fresh snapshot at `fresh` and its listing; None when it cannot be taken, which leaves every problem as found."""
    sealed_database.remove(fresh)
    try:
        retake(fresh)
        return Listing(fresh)
    except (sqlite3.Error, OSError):
        return None


def mirror_once(snapshot, media_dir, backup_root, group):
    """One group of `snapshot` mirrored in a single pass, for callers with no live database to look at again."""
    run = _Mirror(media_dir, backup_root)
    listing = Listing(snapshot)
    run.sync(listing, (group,))
    return run.tallies_for(listing)[group]
