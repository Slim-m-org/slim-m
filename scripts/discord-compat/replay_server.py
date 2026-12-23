#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Plays a recording of a real Discord server, with slimm-fake-discord as its owner.

    replay_server.py recording=FOLDER fake=target/release/slimm-fake-discord

Prints the same line as slimm-fake-discord, so import_speed.py can use it as `--fake`.
Reading is answered from the recording; the bot, its command and the owner are made up.
"""

import json
import signal
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from checked import loopback, pairs, plain_path, program

given = pairs([arg for arg in sys.argv[1:] if "=" in arg])
folder = Path(given["recording"])


class Replay(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    recording: dict = {}
    fake: dict = {}
    parents: dict = {}

    def log_message(self, *_):
        """Says nothing: the output holds the one line for import_speed.py."""

    def answer(self, status: int, body: bytes, is_file=False):
        self.send_response(status)
        self.send_header("Content-Type", "application/octet-stream" if is_file else "application/json")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path, _, query = self.path.partition("?")
        if not path.startswith("/api/"):
            return self.file(urllib.parse.unquote(path.lstrip("/")))
        path = path.removeprefix("/api/v10")
        asked = dict(urllib.parse.parse_qsl(query))
        parts = path.strip("/").split("/")
        if parts[0] == "channels" and parts[2:] == ["messages"]:
            return self.answer(200, json.dumps(self.page(parts[1], asked)).encode())
        if path.endswith("/messages/search"):
            return self.answer(200, json.dumps({"total_results": self.count(asked), "messages": []}).encode())
        if parts[:1] == ["guilds"] and parts[2:3] == ["members"] and len(parts) == 4:
            return self.member(parts[3])
        for known, value in self.recording["answers"].items():
            if known.partition("?")[0] == path:
                return self.recorded(value, asked)
        self.pass_on("GET")

    def recorded(self, value, asked: dict):
        if isinstance(value, dict) and "_status" in value:
            return self.answer(int(value["_status"]), b'{"message": "recorded refusal", "code": 0}')
        first = asked.get("after", "0") == "0" and "before" not in asked
        self.answer(200, json.dumps(value if first else []).encode())

    def member(self, wanted: str):
        lists = (held for path, held in self.recording["answers"].items() if "/members?" in path)
        for person in (p for held in lists for p in held):
            if person["user"]["id"] == wanted:
                return self.answer(200, json.dumps(person).encode())
        self.answer(404, b'{"message": "Unknown Member", "code": 10007}')

    def count(self, asked: dict) -> int:
        """A channel with its threads, both bounds left out: what Discord's search answers."""
        head = asked["channel_id"]
        above, below = int(asked.get("min_id", 0)), int(asked.get("max_id", 1 << 63))
        said = (m for channel, held in self.recording["messages"].items() if head in (channel, self.parents.get(channel)) for m in held)
        return sum(above < int(m["id"]) < below for m in said)

    def page(self, channel: str, asked: dict) -> list:
        said = self.recording["messages"].get(channel, [])
        if "before" in asked:
            said = [m for m in said if int(m["id"]) < int(asked["before"])]
        if "after" in asked:
            said = [m for m in said if int(m["id"]) > int(asked["after"])][-int(asked["limit"]) :]
        return said[: int(asked.get("limit", 50))]

    def file(self, path: str):
        target = (folder / "cdn" / path).resolve()
        if target.is_relative_to((folder / "cdn").resolve()) and target.is_file():
            return self.answer(200, target.read_bytes(), is_file=True)
        self.answer(404, b"")

    def do_POST(self):
        self.pass_on("POST")

    def pass_on(self, method: str):
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        request = urllib.request.Request(self.fake["base"] + plain_path(self.path), method=method, data=body or None)
        for name in ("Authorization", "Content-Type"):
            if self.headers.get(name):
                request.add_header(name, self.headers[name])
        try:
            with urllib.request.urlopen(request, timeout=60) as reply:
                self.answer(reply.status, reply.read())
        except urllib.error.HTTPError as why:
            self.answer(why.code, why.read())


def parents_of(answers) -> dict:
    """The channel of every thread, wherever in the recorded answers it is described."""
    found, open_values = {}, [answers]
    while open_values:
        value = open_values.pop()
        if isinstance(value, dict):
            if "thread_metadata" in value:
                found[value["id"]] = value["parent_id"]
            open_values.extend(value.values())
        elif isinstance(value, list):
            open_values.extend(value)
    return found


def main():
    signal.signal(signal.SIGTERM, lambda *_: sys.exit())
    started = subprocess.Popen([program(given["fake"]), "messages=100", "people=5", "speed=0"], stdout=subprocess.PIPE, text=True)
    fake = json.loads(started.stdout.readline())
    fake["base"] = loopback(fake["base"])
    ask = urllib.request.Request(f"{fake['base']}/api/v10/guilds/{fake['guild']}", headers={"Authorization": f"Bot {fake['token']}"})
    owner = json.load(urllib.request.urlopen(ask, timeout=60))["owner_id"]
    server = ThreadingHTTPServer(("127.0.0.1", 0), Replay)
    base = f"http://127.0.0.1:{server.server_port}"
    raw = (folder / "recording.json").read_text()
    recorded = json.loads(raw)
    real_owner = recorded["answers"][f"/guilds/{recorded['guild']}"]["owner_id"]
    for real, made_up in ((recorded["guild"], fake["guild"]), (real_owner, owner), ("https://cdn.discordapp.com", base)):
        raw = raw.replace(real, str(made_up))
    Replay.recording, Replay.fake = json.loads(raw), fake
    Replay.parents = parents_of(Replay.recording["answers"])
    messages = sum(map(len, Replay.recording["messages"].values()))
    print(json.dumps({**fake, "base": base, "cdn": base, "messages": messages, "threads": 0}), flush=True)
    try:
        server.serve_forever()
    finally:
        started.kill()


if __name__ == "__main__":
    main()
