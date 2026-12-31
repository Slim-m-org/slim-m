# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What docs/OPERATING.md says a compose file passes to the server is what it passes."""

import re
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from test_compose_hardening import service_blocks  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
ROW = re.compile(r"^\| `(\w+)` \|.*\| ([^|]*) \|$", re.M)


def passed_by(compose: str) -> set[str]:
    server = service_blocks((ROOT / compose).read_text())["server"]
    return set(re.findall(r"^      (\w+):", server.split("    environment:\n", 1)[1], re.M))


class SettingsTableTest(unittest.TestCase):
    def test_the_last_column_is_true(self) -> None:
        always, with_voice = passed_by("docker-compose.yml"), passed_by("docker-compose.voice.yml")
        rows = ROW.findall((ROOT / "docs/OPERATING.md").read_text())
        self.assertGreater(len(rows), 50)
        for name, says in rows:
            with self.subTest(name):
                self.assertEqual(says.startswith("yes"), name in always)
                self.assertEqual(says.startswith("voice overlay"), name in with_voice - always)

    def test_encrypted_calls_are_off_unless_asked_for(self) -> None:
        server = service_blocks((ROOT / "docker-compose.voice.yml").read_text())["server"]
        self.assertIn("SLIMM_ENCRYPTED_CALLS: ${SLIMM_ENCRYPTED_CALLS:-off}", server)


if __name__ == "__main__":
    unittest.main()
