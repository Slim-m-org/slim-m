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
DEFAULT_IMAGE = "ghcr.io/slim-m-org/slim-m-server"


def is_sealed(database):
    """Whether the identity seed in `database` is sealed, so a copy of it needs the data key."""
    try:
        conn = sqlite3.connect(Path(database).resolve().as_uri() + "?mode=ro&immutable=1", uri=True)
    except sqlite3.Error:
        return False
    try:
        row = conn.execute(
            "SELECT secret_key_sealed IS NOT NULL FROM server_identity WHERE id = 1").fetchone()
    except sqlite3.Error:
        return False
    finally:
        conn.close()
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
            "--user", f"{os.getuid()}:{os.getgid()}",
            "-v", f"{snapshot.parent}:/restore/db:ro", "-v", f"{key_file}:/restore/key:ro",
            image or default_image(), CHECK,
            "--db", f"/restore/db/{snapshot.name}", "--key-file", "/restore/key"]


def _which(name):
    import shutil
    return shutil.which(name)


def hand_check(database):
    """What an operator runs by hand when this process cannot run the check itself."""
    return (f"slimm-server {CHECK} --db {database} --key-file <your key file>, from the server "
            f"image ({default_image()})")


def vet(snapshot, args, runner=None):
    """(refusal, note): why a sealed snapshot cannot be restored with this key, or what to tell."""
    if not is_sealed(snapshot):
        return None, None
    if not args.data_key_file:
        return (f"{snapshot.name} has its server identity sealed under the data key, so it cannot "
                "be restored without that key. Pass --data-key-file with your copy of it, which "
                "is the file SLIMM_DATA_KEY_FILE points to when you use one.", None)
    command = check_command(snapshot, args.data_key_file, args.check_data_key_with,
                            args.server_image)
    if command is None:
        return None, (f"the key was not checked against the database, because there is no docker "
                      f"here. Before starting the server run {hand_check('/data/slimm.db')}")
    result = (runner or subprocess.run)(command, capture_output=True, text=True)
    if result.returncode != 0:
        detail = (result.stderr or result.stdout or "").strip() or f"exit {result.returncode}"
        return (f"the key in {args.data_key_file} does not open the sealed rows in "
                f"{snapshot.name}, so nothing was restored: {detail}", None)
    return None, "the data key opens the sealed rows in the restored database"
