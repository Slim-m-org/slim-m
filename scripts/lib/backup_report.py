# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What backup_lib.py tells the operator about a run, and which of its findings are only warnings."""
import sys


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
    lines = (("MISSING SOURCE FILE", group["missing_source"]),
             ("LIVE FILE DOES NOT MATCH THE SNAPSHOT", group["mismatched"]),
             ("SOURCE DAMAGED, MIRROR KEPT", group["damaged_source"]),
             ("MALFORMED ID", group["malformed"]))
    for marker, entries in lines:
        for entry in entries:
            print(f"  {marker}  {entry}", file=sys.stderr)


def warnings_for(*mirrors):
    """Gaps the restore drill judges against the mirror, so they never stop it from running."""
    found = []
    orphaned = sum(len(mirror["missing_source"]) for mirror in mirrors)
    if orphaned:
        found.append(
            f"the live deployment has orphaned database rows with no file behind them ({orphaned})"
        )
    malformed = sum(len(mirror["malformed"]) for mirror in mirrors)
    if malformed:
        found.append(
            f"the database holds rows whose id is not a well-formed reference, "
            f"skipped rather than mirrored ({malformed})"
        )
    damaged = sum(len(mirror["damaged_source"]) for mirror in mirrors)
    if damaged:
        found.append(f"{damaged} live file(s) fail the sealed format and were not mirrored over "
                     "the copy already there")
    mismatched = sum(len(mirror["mismatched"]) for mirror in mirrors)
    if mismatched:
        found.append(f"{mismatched} live file(s) do not match the digest the snapshot recorded, so "
                     "the mirror keeps what it had: either the file was rewritten during the "
                     "backup, so run it again, or it is damaged on disk")
    return found
