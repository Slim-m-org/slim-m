# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Opt-in age encryption for the nightly backup (deploy/README.md, Encrypted backups).

With an age recipient file the database snapshot and the module data files are written as
`<name>.age` beside a `<name>.age.sha256` holding the ciphertext's digest at the moment it was
written. The nightly drill has no identity, so it checks the structure and that digest, which
catches bit rot without opening anything. A restore or a manual drill passes the offline
identity and gets a plain view of the root to run the ordinary checks on, which also checks
every authentication tag. Media mirrors stay plain until the sealed blob format (phase 3).
"""
import argparse
import contextlib
import os
import shutil
import subprocess
import tempfile
import time
from pathlib import Path

import backup_modules
import file_digest
import sealed_database

SUFFIX = ".age"
DIGEST_SUFFIX = ".sha256"
HEADER = b"age-encryption.org/v1"
STAGING = ".staging"
# What a view leaves out: scratch space and the encrypted trees it rebuilds.
NOT_LINKED = {"db", "modules", "restore-drill", STAGING}
# A scratch copy younger than this may belong to a run still going.
STALE_SCRATCH_AGE_S = 6 * 60 * 60


class AgeError(Exception):
    """The age binary failed, or an encrypted file is not what was written."""


def _age(*args):
    binary = os.environ.get("SLIMM_AGE_BIN", "age")
    try:
        done = subprocess.run([binary, *map(str, args)], capture_output=True, text=True, check=False)
    except OSError as error:
        raise AgeError(f"cannot run {binary}: {error}") from error
    if done.returncode != 0:
        raise AgeError(f"age failed: {done.stderr.strip() or done.returncode}")


def digest_path(path):
    return Path(str(path) + DIGEST_SUFFIX)


def encrypt(source, dest, recipients_file):
    """Writes dest and its digest file; a cut-off run never leaves a half file under the real name."""
    if not Path(recipients_file).is_file():
        raise AgeError(f"no age recipient file at {recipients_file}")
    partial = dest.with_name(f".{dest.name}.partial")
    try:
        _age("--encrypt", "-R", recipients_file, "-o", partial, source)
        digest = file_digest.sha256_of_file(partial)[0]
        digest_path(dest).write_text(f"{digest}  {dest.name}\n")
        os.replace(partial, dest)
    finally:
        partial.unlink(missing_ok=True)
    return digest


def decrypt(source, dest, identity_file):
    if not Path(identity_file).is_file():
        raise AgeError(f"no age identity file at {identity_file}")
    _age("--decrypt", "-i", identity_file, "-o", dest, source)


def recorded_digest(path):
    try:
        return digest_path(path).read_text().split()[0]
    except (OSError, IndexError):
        return None


def problem_with(path):
    """Why this ciphertext file is not what was written, or None; needs no identity."""
    try:
        with Path(path).open("rb") as handle:
            head = handle.read(len(HEADER))
    except OSError as error:
        return f"unreadable: {error}"
    if head != HEADER:
        return "is not an age file"
    recorded = recorded_digest(path)
    if recorded is None:
        return "has no recorded digest"
    if file_digest.sha256_of_file(path)[0] != recorded:
        return "does not match the digest recorded when it was written"
    return None


def encrypted_snapshots(backup_root):
    return sorted(Path(backup_root, "db").glob(f"slimm-*.db{SUFFIX}"))


def encrypted_modules(backup_root):
    return sorted(Path(backup_root, "modules").glob(f"*.db{SUFFIX}"))


def is_encrypted(backup_root):
    return bool(encrypted_snapshots(backup_root))


def plaintext_snapshots(backup_root):
    return sorted(Path(backup_root, "db").glob("slimm-*.db"))


def newest_snapshot(backup_root):
    """The latest snapshot of either kind, by the timestamp in its name."""
    both = [*plaintext_snapshots(backup_root), *encrypted_snapshots(backup_root)]
    return max(both, key=lambda path: path.name.removesuffix(SUFFIX), default=None)


def needs_identity(backup_root, which="newest"):
    """Whether opening `which` ("newest", "all" or one snapshot path) means decrypting something."""
    if isinstance(which, Path):
        return which.name.endswith(SUFFIX)
    if which == "all":
        return is_encrypted(backup_root)
    newest = newest_snapshot(backup_root)
    return newest is not None and newest.name.endswith(SUFFIX)


def needs_view(backup_root, which, identity_file):
    """Whether the restore needs a decrypted view: a sealed snapshot, or sealed module files and an identity."""
    return needs_identity(backup_root, which) or bool(identity_file and encrypted_modules(backup_root))


def seal_modules(staging_root, backup_root, recipients_file):
    """Encrypts the staged module files into the mirror and drops any plain copy of them."""
    sealed = []
    for source in backup_modules.module_files(Path(staging_root, "modules")):
        dest_dir = Path(backup_root, "modules")
        dest_dir.mkdir(parents=True, exist_ok=True)
        encrypt(source, dest_dir / f"{source.name}{SUFFIX}", recipients_file)
        (dest_dir / source.name).unlink(missing_ok=True)
        digest = Path(f"{source}{sealed_database.DIGEST_SUFFIX}")
        if digest.is_file():
            shutil.copyfile(digest, dest_dir / digest.name)
        sealed.append(source.name)
    return sealed


@contextlib.contextmanager
def staging(backup_root, name):
    """A private scratch directory for the plain snapshot, gone when the run ends."""
    sweep_stale(backup_root)
    root = Path(backup_root, STAGING)
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    path = root / name
    path.mkdir(mode=0o700)
    try:
        yield path
    finally:
        shutil.rmtree(path, ignore_errors=True)
        with contextlib.suppress(OSError):
            root.rmdir()


def _is_stale(path, cutoff):
    try:
        return path.stat().st_mtime < cutoff
    except OSError:
        return False


def sweep_stale(backup_root):
    """Removes what a killed run left: plain staged copies, half-written ciphertext, decrypted views."""
    cutoff = time.time() - STALE_SCRATCH_AGE_S
    root = Path(backup_root)
    leftovers = [*Path(root, STAGING).glob("*"), *root.glob("restore-drill/.age-view-*"),
                 *root.glob("db/.*.partial"), *root.glob("modules/.*.partial")]
    for path in leftovers:
        if _is_stale(path, cutoff):
            if path.is_dir():
                shutil.rmtree(path, ignore_errors=True)
            else:
                path.unlink(missing_ok=True)


def drill(backup_root):
    """The nightly check without an identity: every retained ciphertext file against its digest."""
    files = encrypted_snapshots(backup_root) + encrypted_modules(backup_root)
    if not files:
        print(f"no encrypted snapshot found under {backup_root}/db/")
        return 1
    broken = [(path, problem_with(path)) for path in files]
    broken = [(path, problem) for path, problem in broken if problem]
    print(f"encrypted files: {len(files) - len(broken)}/{len(files)} match what was written "
          "(authentication tags need the identity: the manual drill)")
    for path, problem in broken:
        print(f"  BROKEN     {path.relative_to(backup_root)} {problem}")
    print("FAIL" if broken else "PASS")
    return 1 if broken else 0


def _decrypt_checked(source, dest, identity_file):
    problem = problem_with(source)
    if problem:
        raise AgeError(f"{source.name} {problem}")
    decrypt(source, dest, identity_file)


def _link_others(backup_root, view):
    for entry in Path(backup_root).iterdir():
        if entry.name not in NOT_LINKED:
            (view / entry.name).symlink_to(entry.resolve())


def _chosen(snapshots, which):
    if which == "all":
        return snapshots
    if isinstance(which, Path):
        return [which] if which.name.endswith(SUFFIX) else []
    return snapshots[-1:]


def _build_view(backup_root, identity_file, view, which):
    root = Path(backup_root)
    (view / "db").mkdir()
    (view / "modules").mkdir()
    for plain in plaintext_snapshots(root):
        (view / "db" / plain.name).symlink_to(plain.resolve())
    for facts in root.glob(f"db/slimm-*.db{sealed_database.FACTS_SUFFIX}"):
        (view / "db" / facts.name).symlink_to(facts.resolve())
    for digest in root.glob(f"modules/*.db{sealed_database.DIGEST_SUFFIX}"):
        (view / "modules" / digest.name).symlink_to(digest.resolve())
    snapshots = encrypted_snapshots(root)
    chosen = _chosen(snapshots, which)
    for source in chosen:
        _decrypt_checked(source, view / "db" / source.name.removesuffix(SUFFIX), identity_file)
    for plain in backup_modules.module_files(root / "modules"):
        (view / "modules" / plain.name).symlink_to(plain.resolve())
    for source in encrypted_modules(root):
        name = source.name.removesuffix(SUFFIX)
        (view / "modules" / name).unlink(missing_ok=True)
        _decrypt_checked(source, view / "modules" / name, identity_file)
    _link_others(root, view)


@contextlib.contextmanager
def plain_view(backup_root, identity_file, scratch_parent, which="newest"):
    """A temporary backup root the ordinary restore and drill code can read, decrypted with the identity.

    `which` is "newest", "all", or the one encrypted snapshot path to open; the scratch is removed on exit.
    """
    if not identity_file:
        raise AgeError("this backup is encrypted: pass --age-identity with the offline identity file")
    Path(scratch_parent).mkdir(parents=True, exist_ok=True)
    view = Path(tempfile.mkdtemp(prefix=".age-view-", dir=scratch_parent))
    try:
        _build_view(backup_root, identity_file, view, which)
        yield view
    finally:
        shutil.rmtree(view, ignore_errors=True)


def redirect(args, view):
    """The same arguments pointed at the view; an explicit snapshot is the decrypted copy of itself."""
    explicit = Path(args.db_snapshot) if args.db_snapshot else None
    plain = Path(view, "db", explicit.name.removesuffix(SUFFIX)) if explicit else None
    return argparse.Namespace(**{**vars(args), "db_snapshot": plain, "backup_root": str(view)})
