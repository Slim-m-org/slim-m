# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The call ports are published for IPv4 only: each port and family costs a docker-proxy process of about 5 MB."""

import re
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from config_source import strip_comments  # noqa: E402

VOICE = Path(__file__).resolve().parents[2] / "docker-compose.voice.yml"


class CallPortsTest(unittest.TestCase):
    def test_every_call_port_names_the_ipv4_address(self) -> None:
        ports = re.findall(r'^\s+- "(\S*\$\{LIVEKIT_\S+)"$', strip_comments(VOICE.read_text()), re.M)
        self.assertEqual(len(ports), 4)
        for port in ports:
            self.assertTrue(port.startswith("0.0.0.0:${LIVEKIT_"), port)


if __name__ == "__main__":
    unittest.main()
