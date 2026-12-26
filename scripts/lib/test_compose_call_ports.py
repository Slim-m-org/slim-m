# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What makes calls reach LiveKit in the voice overlay on every host.

The ports are published for IPv4 only, because each port and address family costs a
docker-proxy process, and LiveKit is told which of its two networks leads outside.
"""

import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from config_source import strip_comments  # noqa: E402

VOICE = strip_comments((Path(__file__).resolve().parents[2] / "docker-compose.voice.yml").read_text())
ENTRYPOINT = re.search(r"entrypoint:\n\s+- /bin/sh\n\s+- -c\n\s+- \|\n((?: {8}.*\n)+)", VOICE)


def start(route: str) -> str:
    """Runs the overlay's entrypoint with a fake `ip` and a server that prints its config."""
    with tempfile.TemporaryDirectory() as folder:
        (Path(folder) / "ip").write_text(f"#!/bin/sh\nprintf '{route}'\n")
        (Path(folder) / "server").write_text('#!/bin/sh\necho "$LIVEKIT_CONFIG"\n')
        for name in ("ip", "server"):
            (Path(folder) / name).chmod(0o755)
        script = ENTRYPOINT.group(1).replace("$$", "$").replace("/livekit-server", f"{folder}/server")
        env = {**os.environ, "PATH": f"{folder}:{os.environ['PATH']}", "LIVEKIT_CONFIG": "- CALL_INTERFACE\nkey: a%sb"}
        return subprocess.run(["sh", "-c", script, "x"], env=env, capture_output=True, text=True, check=True).stdout


class CallPortsTest(unittest.TestCase):
    def test_every_call_port_names_the_ipv4_address(self) -> None:
        ports = re.findall(r'^\s+- "(\S*\$\{LIVEKIT_\S+)"$', VOICE, re.M)
        self.assertEqual(len(ports), 4)
        for port in ports:
            self.assertTrue(port.startswith("0.0.0.0:${LIVEKIT_"), port)

    def test_livekit_uses_only_the_interface_that_leads_outside(self) -> None:
        self.assertRegex(VOICE, r"interfaces:\n\s+includes:\n\s+- CALL_INTERFACE\n")
        route = r"default via 172.18.0.1 dev eth1 \n172.19.0.0/16 dev eth0 \n"
        self.assertEqual(start(route), "- eth1\nkey: a%sb\n")

    def test_without_a_default_route_it_falls_back_to_the_first_interface(self) -> None:
        self.assertEqual(start(r"172.19.0.0/16 dev eth0 \n"), "- eth0\nkey: a%sb\n")


if __name__ == "__main__":
    unittest.main()
