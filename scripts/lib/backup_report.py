# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What backup_lib.py tells the operator about a run, and which of its findings are only warnings.

Every problem a group reports was looked at again in a fresh snapshot (backup_mirror.py), so
one whose row stayed the same is real, and one whose row kept changing is named as changed
during the backup rather than blamed on the live data.
"""
import sys

import mirror_files

_MARKERS = (
    (mirror_files.MISSING_SOURCE, "MISSING SOURCE FILE"),
    (mirror_files.MISMATCHED, "LIVE FILE DOES NOT MATCH THE SNAPSHOT"),
    (mirror_files.DAMAGED_SOURCE, "SOURCE DAMAGED, MIRROR KEPT"),
    (mirror_files.LIVE_DAMAGED, "SOURCE DAMAGED, MIRROR KEPT"),
    (mirror_files.CHANGED, "CHANGED DURING THE BACKUP"),
    (mirror_files.MALFORMED_ID, "MALFORMED ID"),
)

_WARNINGS = (
    (mirror_files.CHANGED, "{n} file(s) changed while the backup ran (deleted, replaced or uploaded "
                           "again after the snapshot) and kept changing, so this snapshot lacks "
                           "them and fails its drill; the next run takes them"),
    (mirror_files.MISSING_SOURCE, "the live deployment has orphaned database rows with no file "
                                  "behind them ({n})"),
    (mirror_files.MALFORMED_ID, "the database holds rows whose id is not a well-formed reference, "
                                "skipped rather than mirrored ({n})"),
    (mirror_files.DAMAGED_SOURCE, "{n} live file(s) fail the sealed format and the mirror has no "
                                  "good copy of them"),
    (mirror_files.MISMATCHED, "{n} live file(s) do not match the digest the database recorded "
                              "for them and the mirror has no copy of the recorded bytes: they "
                              "are damaged on disk, or were changed without the server recording "
                              "it"),
    (mirror_files.LIVE_DAMAGED, "{n} live file(s) are damaged or missing while the mirror holds a "
                                "good copy, so the live server cannot serve them; restoring this "
                                "backup brings them back"),
)


def print_report(dest_db, manifest, removed):
    modules = manifest["modules"]
    print(
        f"snapshot: {dest_db} ({manifest['snapshot_bytes']} bytes, "
        f"{manifest['vacuum_seconds']:.3f}s)"
    )
    _print_group("attachments", manifest["attachments"])
    _print_group("avatars", manifest["avatars"])
    _print_group("banners, icons and originals", manifest["side_files"])
    print(f"modules: {len(modules['copied'])}/{modules['total']} data files copied")
    for reason in modules["failed"]:
        print(f"  FAILED  modules/{reason}", file=sys.stderr)
    if removed:
        print(f"pruned {len(removed)} older snapshot(s): {', '.join(removed)}")


def _print_group(title, group):
    print(
        f"{title}: {group['copied']} copied ({group['repaired']} repaired, "
        f"{group['kept_older']} older copies kept in versions/), "
        f"{group['already_present']} already present, "
        f"{len(group['missing_source'])} missing on disk"
    )
    for problem, marker in _MARKERS:
        for entry in group[problem]:
            print(f"  {marker}  {entry}", file=sys.stderr)


def warnings_for(*mirrors):
    """Gaps and damage the restore drill judges against the mirror, so they never stop it from running."""
    found = []
    for problem, text in _WARNINGS:
        count = sum(len(mirror[problem]) for mirror in mirrors)
        if count:
            found.append(text.format(n=count))
    return found
