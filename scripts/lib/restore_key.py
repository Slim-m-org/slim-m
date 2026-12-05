# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The data key side of a restore: is the database sealed, and does the supplied key open it.

Opening a sealed row needs NaCl secretbox, which the standard library cannot do, so the check
is the server's own `slimm-server check-data-key`, run from the server image.
"""
import os
import shlex
import sqlite3
import subprocess
from pathlib import Path

CHECK = "check-data-key"
KEY_FILE = "slimm-data.key"
DEFAULT_IMAGE = "ghcr.io/slim-m-org/slim-m-server"


_SEALED_SEED = "SELECT secret_key_sealed IS NOT NULL FROM server_identity WHERE id = 1"
# Values a server started on a new key reads as lost, which an operator may accept; the seed they may not.
_SEALED_VALUES = (
    "SELECT EXISTS (SELECT 1 FROM sealed_blobs)",
    "SELECT EXISTS (SELECT 1 FROM user_totp_factors WHERE secret LIKE 'enc1:%')",
    "SELECT EXISTS (SELECT 1 FROM module_settings WHERE value LIKE 'msec1:%')",
    "SELECT EXISTS (SELECT 1 FROM profile_files WHERE stored_name LIKE '%.sealed')",
)


def is_sealed(database):
    """Whether anything in `database` is sealed under the data key, so a copy of it needs the key."""
    return _any_sealed(database, (_SEALED_SEED, *_SEALED_VALUES))


def holds_sealed_seed(database):
    """Whether the server identity seed is sealed, which a server on another key cannot replace."""
    return _any_sealed(database, (_SEALED_SEED,))


def _any_sealed(database, queries):
    try:
        conn = sqlite3.connect(Path(database).resolve().as_uri() + "?mode=ro&immutable=1", uri=True)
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


def check_command(snapshot, key_file, template=None, image=None, docker_found=None):
    """The argv that checks `key_file` against `snapshot`, or None when nothing here can run it."""
    snapshot, key_file = Path(snapshot).resolve(), Path(key_file).resolve()
    if template:
        return [part.format(db=snapshot, key=key_file) for part in shlex.split(template)]
    if docker_found is None:
        docker_found = _which("docker")
    if not docker_found:
        return None
    return ["docker", "run", "--rm", "--network", "none",
            "--user", _owner_of(key_file),
            "-v", f"{snapshot.parent}:/restore/db:ro", "-v", f"{key_file}:/restore/key:ro",
            image or default_image(), CHECK,
            "--db", f"/restore/db/{snapshot.name}", "--key-file", "/restore/key"]


def _owner_of(path):
    """The uid:gid that owns `path`, the one user certain to read a key laid out for the server."""
    info = Path(path).stat()
    return f"{info.st_uid}:{info.st_gid}"


def _which(name):
    import shutil
    return shutil.which(name)


def hand_check(database):
    """What an operator runs by hand when this process cannot run the check itself."""
    return (f"slimm-server {CHECK} --db {database} --key-file <your key file>, from the server "
            f"image ({default_image()})")


WRONG_KEY = "does not open the sealed rows"


def _key_to_check(args):
    """The key to check: the one supplied, else the one already in the data directory."""
    if args.data_key_file:
        return args.data_key_file
    existing = Path(args.data_dir, KEY_FILE)
    return str(existing) if existing.is_file() and not args.key_in_environment else None


def vet(snapshot, args, runner=None):
    """(refusal, note): why a sealed snapshot cannot be restored with this key, or what to tell."""
    if not is_sealed(snapshot):
        return None, None
    key = _key_to_check(args)
    if not key:
        if holds_sealed_seed(snapshot):
            return (f"{snapshot.name} holds a server identity sealed under the data key, so it "
                    "cannot be restored without that key. Pass --data-key-file with your copy of "
                    "it, which is the file SLIMM_DATA_KEY_FILE points to when you use one.", None)
        return None, None
    if not args.key_in_environment and not os.access(key, os.R_OK):
        return (f"cannot read {key} as this user, so it cannot be restored into "
                "the data directory. Run the restore as the file's owner, or add "
                "--key-in-environment when the deployment keeps the key itself.", None)
    command = check_command(snapshot, key, args.check_data_key_with, args.server_image)
    if command is None:
        return _unchecked(args)
    result = (runner or subprocess.run)(command, capture_output=True, text=True)
    if result.returncode != 0:
        detail = (result.stderr or result.stdout or "").strip() or f"exit {result.returncode}"
        if WRONG_KEY in detail:
            return (f"the key in {key} {WRONG_KEY} in {snapshot.name}, so "
                    f"nothing was restored: {detail}", None)
        return (f"the key check could not run, so nothing was restored: {detail}", None)
    return None, "the data key opens the sealed rows in the restored database"


def _unchecked(args):
    """A sealed restore whose key nothing here can check is refused unless the operator accepts it."""
    note = (f"the key was not checked against the database, because there is no docker here. "
            f"Before starting the server run {hand_check('/data/slimm.db')}")
    if getattr(args, "skip_key_check", False):
        return None, note
    return (f"{note}. Pass --skip-key-check to restore anyway, or run the restore from a host "
            "with docker, or give --check-data-key-with a command that runs the check.", None)
