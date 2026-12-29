#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Puts the sqlite3mc libraries where sqlite3's build hook looks, before the build.

The hook downloads once and fails the build when the bytes arrive damaged.
This fetches again a bounded number of times and keeps only a file whose
hash matches the list the pinned package ships. The hook hashes the file
again before it uses it, so nothing here can get a wrong one accepted.
A file that arrived with a wrong hash, and never a right one, fails the step.
A download that never arrives only warns: the hook tries for itself, and some
builds do not need the library at all.
"""
from __future__ import annotations

import hashlib
import http.client
import json
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
CLIENT = ROOT / "client"
URL = "https://github.com/simolus3/sqlite3.dart/releases/download/{tag}/{name}"
ATTEMPTS = 3
# git waits forever on a stalled fetch unless told to give up below this many bytes a second.
STALL_LIMITS = {"GIT_HTTP_LOW_SPEED_LIMIT": "1000", "GIT_HTTP_LOW_SPEED_TIME": "60"}

# A Linux runner also builds Android, so each OS lists every library it can be asked for.
ASSETS = {
    "Linux": ("x64.linux", "arm.android", "arm64.android", "x64.android"),
    "Windows": ("x64.windows",),
    "macOS": ("arm64.macos", "x64.macos", "arm64.ios", "arm64.ios_sim", "x64.ios_sim"),
}


class DownloadFailed(Exception):
    pass


class DownloadUnavailable(DownloadFailed):
    """Nothing arrived whole, so there is no wrong file to refuse and the hook may try for itself."""


def asset_name(target: str) -> str:
    if target.endswith(".windows"):
        return f"sqlite3mc.{target}.dll"
    extension = "so" if target.endswith((".linux", ".android")) else "dylib"
    return f"libsqlite3mc.{target}.{extension}"


def library_name(asset: str) -> str:
    """The file name the hook gives the library, without the architecture and OS."""
    stem, _, extension = asset.partition(".")
    return f"{stem}.{extension.rsplit('.', 1)[1]}"


def parse_hashes(source: str) -> tuple[str, dict[str, str]]:
    tag = re.search(r"releaseTag = '([^']+)'", source)
    hashes = dict(re.findall(r"'([^']+)':\s*'([0-9a-f]{64})'", source))
    if not tag or not hashes:
        raise DownloadFailed("asset_hashes.dart no longer has the shape this script reads")
    return tag.group(1), hashes


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def download(url: str) -> bytes:
    with urllib.request.urlopen(url, timeout=60) as response:
        return response.read()


def install(url: str, expected: str, target: Path, fetch=download, sleep=time.sleep) -> None:
    if target.is_file() and sha256(target.read_bytes()) == expected:
        return
    problem = ""
    wrong_hash = False
    for attempt in range(1, ATTEMPTS + 1):
        try:
            data = fetch(url)
        except (OSError, http.client.HTTPException) as error:
            problem = f"download failed: {error}"
        else:
            actual = sha256(data)
            if actual == expected:
                target.parent.mkdir(parents=True, exist_ok=True)
                part = target.with_name(target.name + ".part")
                part.write_bytes(data)
                part.replace(target)
                return
            wrong_hash = True
            problem = f"hash is {actual}, expected {expected}"
        print(f"::warning::{url} attempt {attempt} of {ATTEMPTS}: {problem}", flush=True)
        if attempt < ATTEMPTS:
            sleep(5 * attempt)
    failure = DownloadFailed if wrong_hash else DownloadUnavailable
    raise failure(f"{url} failed {ATTEMPTS} times, last: {problem}")


def install_all(os_name: str, source: str, shared: Path, fetch=download, sleep=time.sleep) -> None:
    tag, hashes = parse_hashes(source)
    for target in ASSETS[os_name]:
        asset = asset_name(target)
        if asset not in hashes:
            raise DownloadFailed(f"{tag} lists no hash for {asset}")
        expected = hashes[asset]
        path = shared / f"download-{expected[:8]}" / library_name(asset)
        install(URL.format(tag=tag, name=asset), expected, path, fetch, sleep)


def package_dir(config: Path) -> Path:
    packages = json.loads(config.read_text())["packages"]
    root = next(p["rootUri"] for p in packages if p["name"] == "sqlite3")
    uri = urllib.parse.urljoin(config.resolve().as_uri(), root)
    return Path(urllib.request.url2pathname(urllib.parse.urlparse(uri).path))


def resolve_packages(flutter: str, sleep=time.sleep) -> None:
    """Runs `flutter pub get`, again when a git dependency's download stalls or breaks off."""
    for attempt in range(1, ATTEMPTS + 1):
        try:
            subprocess.run(
                [flutter, "pub", "get", "--enforce-lockfile"],
                cwd=CLIENT,
                check=True,
                env={**os.environ, **STALL_LIMITS},
            )
            return
        except subprocess.CalledProcessError as error:
            print(f"::warning::flutter pub get attempt {attempt} of {ATTEMPTS}: {error}", flush=True)
            if attempt == ATTEMPTS:
                raise
        sleep(5 * attempt)


def main() -> int:
    """Resolves the workspace first: the hashes come from the package the lockfile pins."""
    # Windows also has a shell script named flutter, which cannot be started from here.
    flutter = shutil.which("flutter.bat" if os.name == "nt" else "flutter") or "flutter"
    resolve_packages(flutter)
    package = package_dir(CLIENT / ".dart_tool" / "package_config.json")
    source = (package / "lib" / "src" / "hook" / "asset_hashes.dart").read_text()
    try:
        install_all(os.environ["RUNNER_OS"], source, CLIENT / ".dart_tool/hooks_runner/shared/sqlite3/build")
    except DownloadUnavailable as error:
        print(f"::warning::{error}; leaving the download to the build hook")
    except DownloadFailed as error:
        print(f"::error::{error}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
