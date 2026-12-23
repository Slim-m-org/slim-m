# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The voice bridge's image is built like the backup image, and compose asks for it at the server's version."""
import re
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from config_source import strip_comments  # noqa: E402
from test_compose_hardening import service_blocks  # noqa: E402

REPO = Path(__file__).resolve().parents[2]
WORKFLOWS = REPO / ".github" / "workflows"


def job(workflow, name):
    text = (WORKFLOWS / f"{workflow}.yml").read_text()
    return text[text.index(f"\n  {name}:\n"):].strip("\n").split("\n\n")[0]


class ImageTest(unittest.TestCase):
    def setUp(self):
        self.reusable = (WORKFLOWS / "voice-bridge-image.yml").read_text()

    def test_compose_runs_it_at_the_server_version(self):
        block = service_blocks((REPO / "docker-compose.yml").read_text())["voice-bridge"]
        self.assertIn("image: ghcr.io/slim-m-org/slim-m-voice-bridge:${SLIMM_VERSION:-latest}", block)

    def test_the_dockerfile_pins_its_base_and_ships_one_unprivileged_binary(self):
        code = strip_comments((REPO / "docker" / "voice-bridge.Dockerfile").read_text())
        self.assertRegex(code, r"FROM golang@sha256:[0-9a-f]{64} AS builder")
        final = code[code.index("FROM scratch"):]
        self.assertIn("USER 65534:65534", final)

    def test_it_builds_natively_merges_by_digest_and_signs(self):
        self.assertIn("ubuntu-24.04-arm", self.reusable)
        self.assertNotIn("qemu", self.reusable.lower())
        self.assertIn("push-by-digest=true", self.reusable)
        self.assertIn("push=${{ inputs.publish }}", self.reusable)
        self.assertRegex(self.reusable, r"cosign sign --yes \"\$\{IMAGE\}@")

    def test_a_build_of_main_moves_latest_only_when_no_newer_one_holds_it(self):
        self.assertIn('main-latest-allowed.sh "$IMAGE" "$GITHUB_SHA")" != true ] || tags="$tags main latest"', self.reusable)
        self.assertNotIn("with:", job("main-builds", "voice-bridge-image"))

    def test_the_release_gives_it_the_server_version_and_publish_paths_publishes_nothing(self):
        self.assertIn("version: ${{ needs.release-please.outputs.server_version }}", job("release", "voice-bridge-image"))
        self.assertIn("publish: false", job("publish-paths", "voice-bridge-image"))

    def test_every_caller_grants_what_signing_needs(self):
        for workflow in ("main-builds", "release", "publish-paths"):
            self.assertTrue(re.search(r"id-token: write", job(workflow, "voice-bridge-image")), workflow)


if __name__ == "__main__":
    unittest.main()
