#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Copies a made-up Discord server into a real server process and measures it.

    import_speed.py --server target/release/slimm-server \
        --fake target/release/slimm-fake-discord --dir /some/empty/folder \
        messages=100000 speed=1

`name=value` pairs go to slimm-fake-discord. A second connection sends an
ordinary message all the while, and its answer times are the point of the run.
`--kill-every` ends the server with SIGKILL again and again, to show that it goes on;
`--kills 5 --kills-within 900` does it at five random moments of the first fifteen minutes.
`--again` then deletes, edits and writes messages all over the made-up server and copies a second time.
One page of the largest channel is empty for no reason meanwhile.
A new copy into an empty server goes to `fresh/slimm.db`, for `same_copy.py` to compare.
Both copies are then compared with the made-up server itself by `against_discord.py`.
"""

import argparse
import json
import os
import random
import re
import secrets
import signal
import sqlite3
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path

from checked import database, loopback, pairs, program

DATABASE = "slimm.db"
IMPORT = "/discord-import"


def uuid7() -> str:
    raw = bytearray(int(time.time() * 1000).to_bytes(6, "big") + os.urandom(10))
    raw[6] = raw[6] & 0x0F | 0x70
    raw[8] = raw[8] & 0x3F | 0x80
    text = raw.hex()
    return "-".join((text[:8], text[8:12], text[12:16], text[16:20], text[20:]))


def percentile(times: list[float], part: float) -> float:
    ordered = sorted(times)
    return round(ordered[min(len(ordered) - 1, int(len(ordered) * part))] * 1000, 1)


def summary(times: list[float]) -> dict:
    if not times:
        return {}
    shown = {f"p{int(p * 100)}_ms": percentile(times, p) for p in (0.5, 0.95, 0.99)}
    return {"sent": len(times), **shown, "worst_ms": round(max(times) * 1000, 1)}


class Server:
    def __init__(self, args, fake: dict):
        self.args, self.fake, self.token, self.process = args, fake, None, None
        self.base = f"http://127.0.0.1:{args.port}"
        self.refresh, self.renew_at, self.renewing = None, float("inf"), threading.Lock()

    def start(self) -> float:
        began = time.monotonic()
        folder = Path(self.args.dir)
        env = {
            "PATH": os.environ["PATH"],
            "SLIMM_PORT": str(self.args.port),
            "SLIMM_BIND_ADDRESS": "127.0.0.1",
            "SLIMM_DATABASE_PATH": str(folder / DATABASE),
            "SLIMM_ATTACHMENTS_DIR": str(folder / "media"),
            "SLIMM_DISCORD_API_URL": f"{self.fake['base']}/api/v10",
            "SLIMM_DISCORD_CDN_URL": self.fake.get("cdn", f"{self.fake['base']}/cdn"),
            "RUST_LOG": "warn",
        }
        log = open(folder / "server.log", "ab")
        self.process = subprocess.Popen([self.args.server], env=env, stdout=log, stderr=log)
        while True:
            try:
                urllib.request.urlopen(f"{self.base}/healthz", timeout=1).read()
                return time.monotonic() - began
            except OSError:
                if self.process.poll() is not None:
                    sys.exit(f"the server ended; see {folder / 'server.log'}")
                time.sleep(0.05)

    def kill(self):
        self.process.send_signal(signal.SIGKILL)
        self.process.wait()

    def stay_signed_in(self):
        """A session's token runs out after a quarter of an hour, a copy may take longer."""
        with self.renewing:
            if time.monotonic() > self.renew_at:
                self.renew_at = float("inf")
                try:
                    self.ask("POST", "/auth/refresh", {"refresh_token": self.refresh})
                except OSError:
                    self.renew_at = time.monotonic() + 5
                    raise

    def ask(self, method: str, path: str, body=None):
        if time.monotonic() > self.renew_at:
            self.stay_signed_in()
        request = urllib.request.Request(self.base + path, method=method)
        if self.token:
            request.add_header("Authorization", f"Bearer {self.token}")
        if body is not None:
            request.add_header("Content-Type", "application/json")
            request.data = json.dumps(body).encode()
        with urllib.request.urlopen(request, timeout=60) as answer:
            raw = answer.read()
        if path in ("/auth/register", "/auth/refresh"):
            held = json.loads(raw)
            self.token, self.refresh, self.renew_at = held["access_token"], held["refresh_token"], time.monotonic() + 300
        return json.loads(raw) if raw else None

    def peak_memory_mb(self) -> int:
        for line in Path(f"/proc/{self.process.pid}/status").read_text().splitlines():
            if line.startswith("VmHWM:"):
                return int(line.split()[1]) // 1024
        return 0


class Talker(threading.Thread):
    """Somebody who writes an ordinary message twice a second."""

    def __init__(self, server: Server, channel: str):
        super().__init__(daemon=True)
        self.server, self.channel = server, channel
        self.times, self.failed, self.running = [], 0, True

    def run(self):
        while self.running:
            began = time.monotonic()
            body = {"id": uuid7(), "content": "just talking while it copies"}
            try:
                self.server.ask("POST", f"/channels/{self.channel}/messages", body)
                self.times.append(time.monotonic() - began)
            except OSError:
                self.failed += 1
            time.sleep(max(0.0, 0.5 - (time.monotonic() - began)))


class Lock(threading.Thread):
    """Asks for the database's one place to write twice a second, and notes how long that took."""

    def __init__(self, database: Path):
        super().__init__(daemon=True)
        self.database, self.waits, self.log_mb, self.running = database, [], 0, True

    def run(self):
        db = sqlite3.connect(self.database, timeout=120, isolation_level=None)
        log = Path(f"{self.database}-wal")
        while self.running:
            began = time.monotonic()
            db.execute("BEGIN IMMEDIATE")
            waited = time.monotonic() - began
            db.execute("ROLLBACK")
            self.waits.append((waited, time.strftime("%H:%M:%S")))
            self.log_mb = max(self.log_mb, log.stat().st_size // 2**20 if log.exists() else 0)
            time.sleep(0.5)
        db.close()

    def found(self) -> dict:
        worst = [[at, round(waited * 1000)] for waited, at in sorted(self.waits, reverse=True)[:20]]
        times = {k: v for k, v in summary([w for w, _ in self.waits]).items() if k != "sent"}
        return {"asked": len(self.waits), **times, "worst": worst, "log_at_most_mb": self.log_mb}


def optimizing(folder: Path) -> list:
    """Each time the server's own PRAGMA optimize took over a second, with its time (UTC); shorter ones are not logged."""
    lines = re.sub(r"\x1b\[[0-9;]*m", "", (folder / "server.log").read_text(errors="replace")).splitlines()
    slow = [line for line in lines if "slow statement" in line and "PRAGMA" in line]
    return [[line[11:19], float(re.search(r"elapsed_secs=([0-9.]+)", line)[1])] for line in slow]


def optimize(file: Path) -> float:
    """How long it takes with nobody else there, by the SQLite of this script."""
    db = database(file, "rw", isolation_level=None)
    db.execute("PRAGMA analysis_limit = 400")
    began = time.monotonic()
    db.execute("PRAGMA optimize").fetchall()
    return round(time.monotonic() - began, 3)


def prepare(server: Server) -> str:
    account = {"username": "admin", "password": secrets.token_urlsafe(), "device_name": "bench"}
    server.ask("POST", "/auth/register", account)
    body = {"id": uuid7(), "name": "talk", "kind": "text"}
    server.talk = server.ask("POST", "/channels", body)["id"]
    return server.talk


def agree(server: Server, fake: dict):
    begun = server.ask("POST", IMPORT, {"token": fake["token"]})
    for _ in range(200):
        try:
            press = urllib.request.Request(f"{fake['base']}/_agree?code={begun['code']}", method="POST")
            urllib.request.urlopen(press, timeout=5).read()
        except urllib.error.HTTPError:
            pass
        if server.ask("GET", IMPORT)["import"]["state"] == "ready":
            return
        time.sleep(0.1)
    sys.exit("the owner never agreed")


def watch(server: Server, args, notes: dict) -> dict:
    """Until it is over; writes down how far it was once a minute."""
    began = last_line = last_kill = last_look = last_answer = time.monotonic()
    phases = notes.setdefault("phase_seconds", {})
    while True:
        try:
            shown = server.ask("GET", IMPORT)["import"]
        except OSError as problem:
            # One slow answer is a finding and no reason to end a run of hours.
            notes["status_failed"] = notes.get("status_failed", 0) + 1
            if server.process.poll() is not None or time.monotonic() - last_answer > 600:
                raise
            print(round(time.monotonic() - began), "no status:", problem, file=sys.stderr, flush=True)
            time.sleep(1)
            continue
        now = last_answer = time.monotonic()
        phases[shown["phase"]] = round(phases.get(shown["phase"], 0) + now - last_look, 1)
        last_look = now
        if shown["state"] in ("done", "failed", "cancelled"):
            return shown
        if shown["state"] == "paused":
            sys.exit(f"it paused: {shown['problem']}")
        if now - last_line >= 60:
            last_line = now
            progress = shown["progress"]
            print(round(now - began), shown["phase"], json.dumps(progress), file=sys.stderr, flush=True)
        if is_time_to_kill(args, now - began, now - last_kill):
            notes.setdefault("killed_at", []).append([round(now - began), shown["phase"], shown["progress"]])
            kill_and_start(server, notes)
            last_kill = time.monotonic()
        time.sleep(0.5)


def is_time_to_kill(args, running: float, since_the_last: float) -> bool:
    if args.kill_at and running >= args.kill_at[0]:
        args.kill_at.pop(0)
        return True
    return bool(args.kill_every) and since_the_last >= args.kill_every


def kill_and_start(server: Server, notes: dict):
    notes["peak_mb"] = max(notes.get("peak_mb", 0), server.peak_memory_mb())
    server.kill()
    notes["kills"] = notes.get("kills", 0) + 1
    notes.setdefault("restart_seconds", []).append(round(server.start(), 2))


def copy(server: Server, fake: dict, args, notes: dict) -> dict:
    """One copy from the owner's yes to the report."""
    agree(server, fake)
    began = time.monotonic()
    server.ask("POST", "/discord-import/start", {"options": json.loads(args.options)})
    over = watch(server, args, notes)
    notes["seconds"] = round(time.monotonic() - began, 1)
    notes["state"] = over["state"]
    notes["peak_mb"] = max(notes.get("peak_mb", 0), server.peak_memory_mb())
    notes["difference_kinds"] = sorted({d["kind"] for d in (over["report"] or {"differences": []})["differences"]})
    return over


def copy_again(server: Server, fake: dict, args) -> dict:
    """What changed since, the copy that brings it, and a new copy of the same server."""
    press = urllib.request.Request(f"{fake['base']}/_go_on", method="POST")
    changed = json.loads(urllib.request.urlopen(press, timeout=60).read())
    press = urllib.request.Request(f"{fake['base']}/_answer_nothing?answers=100&times=1", method="POST")
    changed["empty_page"] = json.loads(urllib.request.urlopen(press, timeout=60).read())["channel"]
    notes, busy = {"changed": changed}, Talker(server, server.talk)
    busy.start()
    copy(server, fake, args, notes)
    busy.running = False
    busy.join()
    notes["send_during"] = {**summary(busy.times), "failed": busy.failed}
    fresh = argparse.Namespace(**{**vars(args), "port": args.port + 1, "dir": str(Path(args.dir) / "fresh"), "kill_every": 0, "kill_at": []})
    Path(fresh.dir).mkdir()
    other = Server(fresh, fake)
    try:
        other.start()
        prepare(other)
        copy(other, fake, fresh, notes.setdefault("fresh", {}))
    finally:
        other.kill()
    return notes


def compare(file: Path, fake: dict) -> bool:
    script = Path(__file__).with_name("against_discord.py")
    return subprocess.run([sys.executable, script, file, fake["base"]], stdout=sys.stderr).returncode == 0


def look_at(file: Path) -> dict:
    """What the database itself says, not the server."""
    db = database(file, "ro")
    one = lambda sql: db.execute(sql).fetchone()[0]
    return {
        "messages": one("SELECT COUNT(*) FROM messages"),
        "in_search": one("SELECT COUNT(*) FROM messages_fts"),
        "copied": one("SELECT SUM(copied) FROM discord_channels"),
        "out_of_order": one(
            "SELECT COUNT(*) FROM (SELECT created_at, LAG(created_at) OVER "
            "(PARTITION BY channel_id ORDER BY seq) AS before FROM messages) WHERE before > created_at"
        ),
        "integrity": one("PRAGMA quick_check"),
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--server", required=True)
    parser.add_argument("--fake", required=True)
    parser.add_argument("--dir", required=True)
    parser.add_argument("--port", type=int, default=18080)
    parser.add_argument("--kill-every", type=float, default=0)
    parser.add_argument("--kills", type=int, default=0)
    parser.add_argument("--kills-within", type=float, default=900)
    parser.add_argument("--kill-seed", type=int, default=1)
    parser.add_argument("--quiet-seconds", type=float, default=30)
    parser.add_argument("--options", default="{}", help="JSON for POST /discord-import/start")
    parser.add_argument("--again", action="store_true", help="change the server and copy a second time")
    args, fake_args = parser.parse_known_args()
    args.server, args.fake = program(args.server), program(args.fake)
    pairs(fake_args)
    dice = random.Random(args.kill_seed)
    args.kill_at = sorted(dice.uniform(3, args.kills_within) for _ in range(args.kills))
    folder = Path(args.dir)
    folder.mkdir(parents=True, exist_ok=True)
    if (folder / DATABASE).exists():
        sys.exit("the folder already holds a database")
    fake_process = subprocess.Popen([args.fake, *fake_args], stdout=subprocess.PIPE, text=True)
    server = None
    try:
        fake = json.loads(fake_process.stdout.readline())
        fake["base"] = loopback(fake["base"])
        server = Server(args, fake)
        server.start()
        channel = prepare(server)
        quiet = Talker(server, channel)
        quiet.start()
        time.sleep(args.quiet_seconds)
        quiet.running = False
        quiet.join()
        agree(server, fake)
        busy, lock = Talker(server, channel), Lock(folder / DATABASE)
        notes, began = {}, time.monotonic()
        server.ask("POST", "/discord-import/start", {"options": json.loads(args.options)})
        busy.start()
        lock.start()
        over = watch(server, args, notes)
        seconds = time.monotonic() - began
        busy.running = lock.running = False
        busy.join()
        lock.join()
        notes["peak_mb"] = max(notes.get("peak_mb", 0), server.peak_memory_mb())
        again = {"again": copy_again(server, fake, args)} if args.again else {}
        server.kill()
        copies = [folder / DATABASE] + ([folder / "fresh" / DATABASE] if args.again else [])
        as_on_discord = {str(copy.relative_to(folder)): compare(copy, fake) for copy in copies}
        report = over["report"] or {"messages": 0, "differences": []}
        result = {
            "given": fake_args,
            "on_discord": {k: fake[k] for k in ("messages", "threads")},
            "state": over["state"],
            "problem": over["problem"],
            "seconds": round(seconds, 1),
            "messages_per_second": round(report["messages"] / seconds),
            "as_on_discord": as_on_discord,
            "database_mb": (folder / DATABASE).stat().st_size // 2**20,
            "media_mb": sum(f.stat().st_size for f in (folder / "media").rglob("*") if f.is_file()) // 2**20,
            "send_before": summary(quiet.times),
            "send_during": {**summary(busy.times), "failed": busy.failed},
            "waits_to_write": lock.found(),
            "slow_optimize_seconds": optimizing(folder),
            "database": look_at(folder / DATABASE),
            "optimize_alone_seconds": optimize(folder / DATABASE),
            "difference_kinds": sorted({d["kind"] for d in report["differences"]}),
            **notes,
            **again,
        }
        print(json.dumps(result, indent=1))
    finally:
        fake_process.terminate()
        if server and server.process.poll() is None:
            server.kill()


if __name__ == "__main__":
    main()
