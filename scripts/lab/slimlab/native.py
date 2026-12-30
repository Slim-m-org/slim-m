# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A throwaway Space without containers: slim-m server, LiveKit and the web app as ordinary programs of this machine, on its own loopback only.

    with Space(built, folder) as space:
        way = space.way()        # the first friend's address is way.url, and way.cut(), way.slow(loss=5), way.back() break it

`built` holds slimm-server, livekit and web/ (the web app). Logs and the database go to `folder`.
"""
import base64
import contextlib
import json
import os
import secrets
import socket
import subprocess
import time
import urllib.request
from pathlib import Path

from .relay import HOST, Ways

BASE = int(os.environ.get("SLIMLAB_PORT", 24000))
# All ports have five digits: the relay writes one address over another of the same length.
SERVER, SIGNAL, TCP, UDP = BASE + 80, BASE + 85, BASE + 86, BASE + 87
# The address the servers believe people come to. Nobody listens there: each friend is shown an address of their own instead.
SHOWN = {"door": BASE, "signal": SIGNAL}


class Program:
    """One server, ended with the Space."""

    def __init__(self, command, env, log, ready, handed=()):
        self.log = Path(log)
        with self.log.open("wb") as out:
            self.process = subprocess.Popen(command, env={"PATH": os.environ["PATH"], "HOME": str(self.log.parent), **env}, cwd=self.log.parent,
                                            stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT, start_new_session=True, pass_fds=handed)
        end = time.monotonic() + 60
        while self.process.poll() is None and time.monotonic() < end:
            with contextlib.suppress(OSError):
                urllib.request.urlopen(ready, timeout=2).read()
                return
            time.sleep(0.2)
        self.end()
        raise RuntimeError(f"{Path(command[0]).name} did not start:\n{self.log.read_text(errors='replace')[-2000:]}")

    def end(self):
        self.process.terminate()
        try:
            self.process.wait(5)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait(10)


class Space:
    def __init__(self, built, folder, name="Lab"):
        self.built, self.folder, self.name = Path(built).resolve(), Path(folder).resolve(), name
        self.programs, self.ways = [], None

    def __enter__(self):
        return self.up()

    def __exit__(self, *_):
        self.down()

    def up(self):
        for made in ("private", "servers"):
            (self.folder / made).mkdir(parents=True, exist_ok=True)
        key, secret = "API" + secrets.token_hex(6), secrets.token_hex(32)
        try:
            self._livekit(key, secret)
            self._server(key, secret)
            self.ways = Ways()
        except Exception:
            self.down()
            raise
        return self

    def _livekit(self, key, secret):
        # Lite: the call server only answers and never calls an app by itself, so no packet finds a way past the relay.
        rtc = {"tcp_port": TCP, "udp_port": UDP, "node_ip": HOST, "use_external_ip": False, "use_ice_lite": True, "enable_loopback_candidate": True, "ips": {"includes": [f"{HOST}/32"]}}
        settings = {"port": SIGNAL, "bind_addresses": [HOST], "rtc": rtc, "keys": {key: secret}, "logging": {"level": "info"}}
        self.programs.append(Program([self.built / "livekit", "--config-body", json.dumps(settings)], {}, self.folder / "servers/livekit.log", f"http://{HOST}:{SIGNAL}"))

    def _server(self, key, secret):
        data = self.folder / "private"
        env = {"SLIMM_PORT": str(SERVER), "SLIMM_SPACE_NAME": self.name, "SLIMM_DATABASE_PATH": str(data / "slimm.db"), "SLIMM_ATTACHMENTS_DIR": str(data / "media"),
               "SLIMM_LIVEKIT_URL": f"ws://{HOST}:{SIGNAL}", "SLIMM_LIVEKIT_SERVICE_URL": f"http://{HOST}:{SIGNAL}", "SLIMM_LIVEKIT_API_KEY": key, "SLIMM_LIVEKIT_API_SECRET": secret,
               "SLIMM_PUBLIC_ADDRESS": f"http://{HOST}:{SHOWN['door']}", "SLIMM_LINK_PREVIEWS": "false", "SLIMM_LOG": "info",
               "SLIMM_DATA_KEY": base64.b64encode(secrets.token_bytes(32)).decode()}
        # By itself the server would listen on every network of the machine.
        with socket.create_server((HOST, SERVER)) as door:
            env["SLIMM_LISTEN_FD"] = str(door.fileno())
            self.programs.append(Program([self.built / "slimm-server"], env, self.folder / "servers/slimm-server.log", f"http://{HOST}:{SERVER}/healthz", (door.fileno(),)))

    def way(self):
        """A new friend's own way to the Space."""
        first = BASE + 100 * (len(self.ways.all) + 1)
        ports = {"door": first, "signal": first + 85, "tcp": first + 86, "udp": first + 87}
        return self.ways.add(ports, {"door": SERVER, "signal": SIGNAL, "tcp": TCP, "udp": UDP}, SHOWN, self.built / "web")

    def link(self, link, way):
        """The same link as it reads for another friend, who has another address."""
        for other in self.ways.all:
            link = link.replace(other.url, way.url)
        return link

    def down(self):
        if self.ways:
            self.ways.close()
            self.ways = None
        for program in reversed(self.programs):
            program.end()
        self.programs = []
