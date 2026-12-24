#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A small REST client for the test server on Discord, which keeps to one server.

It follows the rate limit headers, sends the user agent Discord asks for, and
refuses every path that is not about the one server or one of its channels.
"""

import json
import os
import threading
import time
import urllib.error
import urllib.request
import uuid
from pathlib import Path

from checked import plain_path

API = "https://discord.com/api/v10"
AGENT = "DiscordBot (https://github.com/Slim-m-org/slim-m, 0.1)"


class Refused(Exception):
    def __init__(self, status: int, body: str):
        super().__init__(f"{status}: {body[:300]}")
        self.status = status


class Discord:
    """`token_file` holds JSON with a `token`; the token never leaves this object."""

    def __init__(self, token_file: str, guild: str):
        self._token = json.loads(Path(token_file).read_text())["token"]
        self.guild = guild
        self.channels: set[str] = set()
        self._lock = threading.Lock()
        self._buckets: dict[str, tuple[threading.Lock, list[float]]] = {}
        self.timings: list[tuple[str, float, int]] = []
        for channel in self.ask("GET", f"/guilds/{guild}/channels"):
            self.channels.add(channel["id"])
        for thread in self.ask("GET", f"/guilds/{guild}/threads/active")["threads"]:
            self.channels.add(thread["id"])

    def allow(self, path: str):
        parts = plain_path(path).split("?")[0].strip("/").split("/")
        if parts[0] == "guilds" and parts[1] == self.guild:
            return
        if parts[0] == "channels" and parts[1] in self.channels:
            return
        if parts[0] == "webhooks":
            return
        raise ValueError(f"not about the test server: {path}")

    def ask(self, method: str, path: str, body=None, files=None, reason=None):
        self.allow(path)
        parts = path.split("?")[0].strip("/").split("/")
        shape = f"{method} {parts[0]}/{parts[1]}/" + "/".join(p for p in parts[2:] if not p.isdigit())
        with self._lock:
            lock, reset = self._buckets.setdefault(shape, (threading.Lock(), [0.0]))
        with lock:
            while True:
                time.sleep(max(0.0, reset[0] - time.monotonic()))
                request = self._request(method, path, body, files, reason)
                began = time.monotonic()
                try:
                    with urllib.request.urlopen(request, timeout=60) as answer:
                        raw, headers = answer.read(), answer.headers
                except urllib.error.HTTPError as error:
                    raw, headers = error.read(), error.headers
                    if error.code == 429:
                        wait = float(json.loads(raw).get("retry_after", 5))
                        reset[0] = time.monotonic() + wait
                        self.timings.append((shape + " 429", wait, 0))
                        continue
                    self._learn(headers, reset)
                    raise Refused(error.code, raw.decode(errors="replace")) from None
                self.timings.append((shape, time.monotonic() - began, len(raw)))
                self._learn(headers, reset)
                return json.loads(raw) if raw else None

    @staticmethod
    def _learn(headers, reset: list[float]):
        if headers.get("x-ratelimit-remaining") == "0":
            reset[0] = time.monotonic() + float(headers.get("x-ratelimit-reset-after", 1))

    def _request(self, method, path, body, files, reason):
        request = urllib.request.Request(API + path, method=method)
        request.add_header("User-Agent", AGENT)
        if not path.startswith("/webhooks/") or "/" not in path[10:].strip("/"):
            request.add_header("Authorization", f"Bot {self._token}")
        if reason:
            request.add_header("X-Audit-Log-Reason", reason)
        if files:
            request.data, kind = multipart(body or {}, files)
            request.add_header("Content-Type", kind)
        elif body is not None:
            request.data = json.dumps(body).encode()
            request.add_header("Content-Type", "application/json")
        elif method in ("POST", "PUT"):
            request.data = b""
        return request


def multipart(body: dict, files: list[tuple[str, bytes, str]]) -> tuple[bytes, str]:
    """`files` are (name, bytes, type); fields of a form without payload_json go in `body["_form"]`."""
    line = uuid.uuid4().hex
    out = bytearray()

    def part(disposition: str, kind: str, data: bytes):
        out.extend(f"--{line}\r\nContent-Disposition: form-data; {disposition}\r\n".encode())
        out.extend(f"Content-Type: {kind}\r\n\r\n".encode() + data + b"\r\n")

    form = body.pop("_form", None)
    if form is None:
        part('name="payload_json"', "application/json", json.dumps(body).encode())
    for name, value in (form or {}).items():
        part(f'name="{name}"', "text/plain; charset=utf-8", value.encode())
    for at, (name, data, kind) in enumerate(files):
        field = "file" if form is not None else f"files[{at}]"
        part(f'name="{field}"; filename="{name}"', kind, data)
    out.extend(f"--{line}--\r\n".encode())
    return bytes(out), f"multipart/form-data; boundary={line}"


def from_environment() -> Discord:
    """DISCORD_TOKEN_FILE and DISCORD_GUILD_FILE name files, so that nothing secret is typed."""
    guild = Path(os.environ["DISCORD_GUILD_FILE"]).read_text().strip()
    return Discord(os.environ["DISCORD_TOKEN_FILE"], guild)
