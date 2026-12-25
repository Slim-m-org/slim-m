# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The web client's wiring in the compose files a self-hoster runs."""
import hashlib
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def read(path: str) -> str:
    return (ROOT / path).read_text(encoding="utf-8")


def routes(text: str) -> list[str]:
    return [line.strip() for line in text.splitlines()
            if re.match(r"\s*(@webclient|handle|reverse_proxy)", line)]


class WebClient(unittest.TestCase):
    def test_up_restarts_caddy_when_its_file_changed(self) -> None:
        digest = hashlib.sha256((ROOT / "deploy/Caddyfile").read_bytes()).hexdigest()[:12]
        self.assertIn(f'space.slim-m.caddyfile: "{digest}"', read("docker-compose.yml"),
                      "deploy/Caddyfile changed: put its new digest on the caddy label")

    def test_the_trial_routes_as_the_real_thing_does(self) -> None:
        self.assertEqual(routes(read("deploy/try.yml")), routes(read("deploy/Caddyfile")))
        self.assertIn("@webclient path /app /app/*", read("deploy/Caddyfile"))

    def test_the_trial_runs_the_pinned_caddy(self) -> None:
        pinned = re.search(r"image: (caddy:\S+)", read("docker-compose.yml")).group(1)
        self.assertIn(pinned, read("deploy/try.yml"))


if __name__ == "__main__":
    unittest.main()
