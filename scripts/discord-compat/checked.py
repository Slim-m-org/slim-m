# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Checks of what these tools are given, for all of them the same."""

import os
import re
import sqlite3
from pathlib import Path
from urllib.parse import urlsplit


def loopback(address: str) -> str:
    """The address of a server on this computer; the tools speak to no other."""
    parts = urlsplit(address)
    if parts.scheme != "http" or parts.hostname != "127.0.0.1" or parts.port is None or parts.path.strip("/"):
        raise SystemExit(f"not http://127.0.0.1:PORT: {address}")
    return f"http://127.0.0.1:{int(parts.port)}"


def database(path: Path | str, mode: str, **more) -> sqlite3.Connection:
    """Opens a file that exists; as a URI its name cannot carry options of SQLite."""
    return sqlite3.connect(f"{Path(path).resolve(strict=True).as_uri()}?mode={mode}", uri=True, **more)


def program(path: str) -> str:
    """A file to run, by its full path."""
    found = Path(path).resolve()
    if not found.is_file() or not os.access(found, os.X_OK):
        raise SystemExit(f"not a program: {path}")
    return str(found)


def pairs(given: list[str]) -> dict[str, str]:
    """`name=value` and nothing else, so that none of it can be an option of the program it goes to."""
    for one in given:
        if not re.fullmatch(r"[a-z_]+=[^\0]*", one):
            raise SystemExit(f"not name=value: {one}")
    return {name: value for name, _, value in (one.partition("=") for one in given)}


def plain_path(path: str) -> str:
    """The path of a request that stays below its server's address."""
    parts = path.partition("?")[0].split("/")
    if not path.startswith("/") or ".." in parts or "\\" in path:
        raise ValueError(f"not a plain path: {path}")
    return path
