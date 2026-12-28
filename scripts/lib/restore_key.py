# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The data key side of a restore: is the database sealed, and does the supplied key open it.

Opening a sealed row needs NaCl secretbox, which the standard library cannot do, so the check
is the server's own `slimm-server check-data-key`, run from the server image.
"""
import os
import shlex
import sqlite3
import subprocess
from collections import namedtuple
from pathlib import Path

import sealed_database

CHECK = "check-data-key"
KEY_FILE = "slimm-data.key"
DEFAULT_IMAGE = "ghcr.io/slim-m-org/slim-m-server"


_SEALED_SEED = "SELECT secret_key_sealed IS NOT NULL FROM server_identity WHERE id = 1"
_SEALED_PICTURES = "SELECT EXISTS (SELECT 1 FROM profile_files WHERE stored_name LIKE '%.sealed')"
# Values a server started on a new key reads as lost, which an operator may accept; the seed they may not.
_SEALED_VALUES = (
    "SELECT EXISTS (SELECT 1 FROM sealed_blobs)",
    "SELECT EXISTS (SELECT 1 FROM user_totp_factors WHERE secret LIKE 'enc1:%')",
    "SELECT EXISTS (SELECT 1 FROM module_settings WHERE value LIKE 'msec1:%')",
    _SEALED_PICTURES,
)


def is_sealed(database):
    """Whether anything in `database` is sealed under the data key, so a copy of it needs the key."""
    return sealed_database.is_sealed_snapshot(database) or _any_sealed(database, (_SEALED_SEED, *_SEALED_VALUES))


def key_stays_outside(snapshot, args):
    """Whether the key is only checked: beside an encrypted database it would open every copy of the volume."""
    return args.key_in_environment or sealed_database.is_sealed_snapshot(snapshot)


def holds_sealed_seed(database):
    """Whether the server identity seed is sealed, which a server on another key cannot replace."""
    return sealed_database.is_sealed_snapshot(database) or _any_sealed(database, (_SEALED_SEED,))


def holds_sealed_pictures(database):
    """Whether profile pictures are sealed, which only opening one of the files can check a key on."""
    return _any_sealed(database, (_SEALED_PICTURES,))


def _any_sealed(database, queries):
    try:
        conn = sqlite3.connect(sealed_database.readable(database).resolve().as_uri() + "?mode=ro&immutable=1", uri=True)
    except sqlite3.Error:
        return False
    try:
        return any(_holds(conn, query) for query in queries)
    finally:
        conn.close()


def _holds(conn, query):
    """A table or column an older server never created holds nothing sealed."""
    try:
        row = conn.execute(query).fetchone()
    except sqlite3.Error:
        return False
    return bool(row and row[0])


def default_image():
    return f"{DEFAULT_IMAGE}:{os.environ.get('SLIMM_VERSION') or 'latest'}"


def check_command(snapshot, key_file, template=None, image=None, docker_found=None, media=None):
    """The argv that checks `key_file` against `snapshot`, or None when nothing here can run it.

    `media` holds the avatars/ whose sealed pictures the check tries, the backup root for a restore.
    """
    snapshot, key_file = Path(snapshot).resolve(), Path(key_file).resolve()
    media = Path(media).resolve() if media else None
    if template:
        return [part.format(db=snapshot, key=key_file, media=media or "")
                for part in shlex.split(template)]
    if docker_found is None:
        docker_found = _which("docker")
    if not docker_found:
        return None
    avatars = _pictures_to_try(snapshot, media)
    mounts = ["-v", f"{avatars}:/restore/media/avatars:ro"] if avatars else []
    pictures = ["--media-dir", "/restore/media"] if avatars else []
    return ["docker", "run", "--rm", "--network", "none",
            # With SELinux on, a file in somebody's home is closed to containers; this one only reads.
            "--security-opt", "label=disable",
            "--user", _owner_of(key_file),
            "-v", f"{snapshot.parent}:/restore/db:ro", "-v", f"{key_file}:/restore/key:ro", *mounts,
            image or default_image(), CHECK,
            "--db", f"/restore/db/{snapshot.name}", "--key-file", "/restore/key", *pictures]


def _pictures_to_try(snapshot, media):
    """`media`/avatars when the snapshot seals pictures, asked for only then so an older image still runs the check."""
    avatars = media / "avatars" if media else None
    if avatars and avatars.is_dir() and holds_sealed_pictures(snapshot):
        return avatars.resolve()
    return None


def _owner_of(path):
    """The uid:gid that owns `path`, the one user certain to read a key laid out for the server."""
    info = Path(path).stat()
    return f"{info.st_uid}:{info.st_gid}"


def _which(name):
    import shutil
    return shutil.which(name)


def hand_check(database):
    """What an operator runs by hand when this process cannot run the check itself."""
    media = Path(database).parent / "media"
    return (f"slimm-server {CHECK} --db {database} --key-file <your key file> --media-dir {media}, "
            f"from the server image ({default_image()})")


WRONG_KEY = "does not open the sealed rows"

# What the key check decided: why nothing may be restored, what it said, and what was overridden.
Vetting = namedtuple("Vetting", "refusal note warning", defaults=(None, None, None))


def _key_to_check(args):
    """The key to check: the one supplied, else the one already in the data directory."""
    if args.data_key_file:
        return args.data_key_file
    existing = Path(args.data_dir, KEY_FILE)
    return str(existing) if existing.is_file() and not args.key_in_environment else None


def unreadable(key, args):
    """Why this user cannot read `key`, which a restore that keeps the key in the data directory needs."""
    if not key or args.key_in_environment or os.access(key, os.R_OK):
        return None
    return (f"cannot read {key} as this user, so it cannot be restored into "
            "the data directory. Run the restore as the file's owner, or add "
            "--key-in-environment when the deployment keeps the key itself.")


def vet(snapshot, args, runner=None):
    """The Vetting of `args`'s key for `snapshot`: the server image's check decides, and --skip-key-check overrides it."""
    if not is_sealed(snapshot):
        return Vetting()
    key = _key_to_check(args)
    if not key:
        if holds_sealed_seed(snapshot):
            return Vetting(f"{snapshot.name} holds a server identity sealed under the data key, so it "
                           "cannot be restored without that key. Pass --data-key-file with your copy "
                           "of it, which is the file SLIMM_DATA_KEY_FILE points to when you use one.")
        return Vetting()
    refusal = unreadable(key, args)
    if refusal:
        return Vetting(refusal)
    return _checked(snapshot, key, args, runner) or _unchecked(args)


def vet_encrypted_copy(copy, args, runner=None):
    """The Vetting for a copy the server made of its encrypted database before an update.

    It is under the key the server runs on now, since a change of key deletes the copies. So a key
    nobody can check here stops nothing.
    """
    key = _key_to_check(args)
    if key and not Path(key).is_file():
        return Vetting(f"no key file at {key}, so nothing was restored")
    checked = _checked(copy, key, args, runner) if key else None
    return checked or Vetting(note=(
        "the copy is encrypted and its key was not checked here. The server needs the data key it "
        "ran on until now, in SLIMM_DATA_KEY_FILE or SLIMM_DATA_KEY_FD, and does not start without it"))


def _checked(snapshot, key, args, runner):
    """What the server's own check said of `key`, or None when nothing here can run it."""
    command = check_command(snapshot, key, args.check_data_key_with, args.server_image,
                            media=args.backup_root)
    if command is None:
        return None
    result = (runner or subprocess.run)(command, capture_output=True, text=True)
    if result.returncode == 0:
        said = (result.stdout or "").strip()
        return Vetting(note=f"the key check said: {said}" if said else "the key check passed")
    return _refused(snapshot, key, result, args)


def _refused(snapshot, key, result, args):
    detail = (result.stderr or result.stdout or "").strip() or f"exit {result.returncode}"
    if WRONG_KEY in detail:
        why = f"the key in {key} {WRONG_KEY} in {snapshot.name}"
    else:
        why = "the key check could not run"
    if getattr(args, "skip_key_check", False):
        return Vetting(warning=f"{why}: {detail}. Restored anyway, as --skip-key-check asks; "
                               f"check the key before starting the server: {hand_check('/data/slimm.db')}")
    return Vetting(f"{why}, so nothing was restored: {detail}. Pass --skip-key-check to restore "
                   "it anyway.")


def _unchecked(args):
    """A sealed restore whose key nothing here can check is refused unless the operator accepts it."""
    note = (f"the key was not checked against the database, because there is no docker here. "
            f"Before starting the server run {hand_check('/data/slimm.db')}")
    if getattr(args, "skip_key_check", False):
        return Vetting(note=note)
    return Vetting(f"{note}. Pass --skip-key-check to restore anyway, or run the restore from a "
                   "host with docker, or give --check-data-key-with a command that runs the check.")
