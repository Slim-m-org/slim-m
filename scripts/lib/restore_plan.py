# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Decides what a restore copies, what the data directory already holds, and what nobody has.

Every file the snapshot references ends up in one of four places. The mirror
has a good copy, under its name or kept in versions/, and the data directory
lacks it: copied. The data directory already holds the file at the same size,
and the same sha256 when the snapshot recorded one: left in place. The mirror
lacks it but the data directory being rolled back still has it: kept, which is
every banner and icon of a backup taken before backup_side_files.py existed.
Neither has it: missing, or damaged when the mirror's copy fails its check,
which stops the restore unless the operator passes --allow-missing-files.
"""
from dataclasses import dataclass, field
from pathlib import Path

import backup_modules
import file_digest
import mirror_files
import path_guard
import restore_drill_lib
import snapshot_files


@dataclass
class Plan:
    integrity: str
    copies: list = field(default_factory=list)
    modules: list = field(default_factory=list)
    in_place: int = 0
    kept: list = field(default_factory=list)
    missing: list = field(default_factory=list)
    malformed: list = field(default_factory=list)

    @property
    def gaps(self):
        return len(self.missing) + len(self.malformed)


def _data_directory_holds(dest, size, digest):
    if not mirror_files.is_present(dest, size):
        return False
    return digest is None or file_digest.sha256_of_file(dest)[0] == digest


def _destination(media_dir, entry, status, source):
    """Where a file goes: as recorded, or an unrecorded picture in the form the mirror or the data directory has."""
    directory, name, _, digest = entry
    if digest is None and status == mirror_files.OK:
        name = source.name
    else:
        name = mirror_files.on_disk(Path(media_dir, directory), directory, name, digest)
    return path_guard.contained_path(Path(media_dir, directory), name)


def _unusable(status, detail, label):
    """Why the mirror's copy cannot be restored; None when the mirror simply has none."""
    if status == mirror_files.MISMATCH:
        return f"{label} in the backup does not match its recorded sha256"
    return detail if status == mirror_files.MALFORMED else None


def _plan_twins(plan, twins, backup_root, media_dir):
    for directory, name, size, digest in twins:
        source = mirror_files.find(backup_root, directory, name, size, digest)
        dest = path_guard.contained_path(Path(media_dir, directory), name)
        if source and not _data_directory_holds(dest, size, digest):
            plan.copies.append((source, dest))


def _record_file(plan, entry, status, detail, dest):
    directory, name, size, digest = entry
    label = f"{directory}/{name}"
    if status != mirror_files.OK:
        reason = _unusable(status, detail, label)
        if _data_directory_holds(dest, size, digest):
            plan.kept.append(label)
        else:
            (plan.malformed if reason else plan.missing).append(reason or label)
    elif size is not None and _data_directory_holds(dest, size, digest):
        plan.in_place += 1
    else:
        plan.copies.append((detail, dest))


def _plan_media(plan, snapshot, backup_root, media_dir):
    files, twins, plan.malformed = snapshot_files.referenced_files(snapshot)
    _plan_twins(plan, twins, backup_root, media_dir)
    for entry in files:
        try:
            status, detail = mirror_files.check(backup_root, entry)
            dest = _destination(media_dir, entry, status, detail)
        except path_guard.PathValidationError as error:
            plan.malformed.append(str(error))
            continue
        _record_file(plan, entry, status, detail, dest)


def _plan_modules(plan, snapshot, backup_root, modules_dir):
    checked = backup_modules.check_modules(backup_root, snapshot)
    broken = {name for name, _ in checked["broken"]}
    for source in backup_modules.module_files(Path(backup_root, "modules")):
        if source.name not in broken:
            plan.modules.append(source)
    for name in sorted(broken | set(checked["missing"])):
        held = Path(modules_dir, name).is_file()
        (plan.kept if held else plan.missing).append(f"modules/{name}")


def build(snapshot, backup_root, data_dir):
    """Checks the backup the way restore-drill.py does and returns the plan; nothing is written."""
    plan = Plan(integrity=restore_drill_lib.check_integrity(snapshot))
    if plan.integrity == "ok":
        _plan_media(plan, snapshot, backup_root, Path(data_dir, "media"))
        _plan_modules(plan, snapshot, backup_root, Path(data_dir, "modules"))
    return plan
