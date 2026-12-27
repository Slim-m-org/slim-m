# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The self-host compose file refuses to start without its three required settings, and Caddy sends HSTS."""

import re
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from test_compose_hardening import service_blocks  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]


def required(body: str, name: str) -> bool:
    return re.search(rf"\$\{{{name}:\?[^}}]+\}}", body) is not None


def caddyfile_code() -> str:
    lines = (ROOT / "deploy/Caddyfile").read_text().splitlines()
    return "\n".join(line for line in lines if not line.lstrip().startswith("#"))


class RequiredSettingsTest(unittest.TestCase):
    def setUp(self) -> None:
        self.services = service_blocks((ROOT / "docker-compose.yml").read_text())

    def test_the_server_image_needs_a_pinned_version(self) -> None:
        self.assertTrue(required(self.services["server"], "SLIMM_VERSION"))

    def test_caddy_needs_its_domain_and_email(self) -> None:
        for name in ("SLIMM_API_DOMAIN", "ACME_EMAIL"):
            self.assertTrue(required(self.services["caddy"], name), name)

    def test_the_env_example_leaves_the_version_for_the_operator(self) -> None:
        env = (ROOT / "deploy/.env.example").read_text()
        self.assertRegex(env, r"(?m)^SLIMM_VERSION=$")


class PushRelayTest(unittest.TestCase):
    """A new server uses the official relay; one that only pulls newer files keeps push as it was."""

    RELAY = "https://relay.slim-m.space"

    def test_only_the_env_example_names_the_official_relay(self) -> None:
        env = (ROOT / "deploy/.env.example").read_text()
        self.assertRegex(env, rf"(?m)^SLIMM_PUSH_RELAY_URL={re.escape(self.RELAY)}$")
        for name in ("docker-compose.yml", "docker-compose.voice.yml", "deploy/try.yml"):
            self.assertNotIn("relay.slim-m.space", (ROOT / name).read_text(), name)

    def test_compose_leaves_push_off_when_the_env_says_nothing(self) -> None:
        server = service_blocks((ROOT / "docker-compose.yml").read_text())["server"]
        for name in ("SLIMM_PUSH_RELAY_URL", "SLIMM_PUSH_RELAY_KEY"):
            self.assertIn(f"{name}: ${{{name}:-}}", server)

    def test_the_smoke_test_takes_no_key_from_the_real_relay(self) -> None:
        workflow = (ROOT / ".github/workflows/compose-smoke.yml").read_text()
        copies = workflow.split("cp deploy/.env.example .env")[1:]
        self.assertTrue(copies)
        for step in copies:
            before_up = step.split("docker compose", 1)[0]
            self.assertRegex(before_up, r'echo "SLIMM_PUSH_RELAY_URL="')


class CaddyfileTest(unittest.TestCase):
    def test_the_api_site_sends_hsts_for_a_year_without_subdomains(self) -> None:
        code = caddyfile_code()
        site = code.split("{$SLIMM_API_DOMAIN} {", 1)[1]
        match = re.search(r'header\s+Strict-Transport-Security\s+"([^"]+)"', site)
        self.assertIsNotNone(match)
        self.assertIn("max-age=31536000", match.group(1))
        self.assertNotIn("includeSubDomains", match.group(1))


if __name__ == "__main__":
    unittest.main()
