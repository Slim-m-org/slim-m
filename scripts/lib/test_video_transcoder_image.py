# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The video transcoder's image carries the source its licence asks for, and compose keeps it away from everything."""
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
        self.reusable = (WORKFLOWS / "video-transcoder-image.yml").read_text()
        self.compose = service_blocks((REPO / "docker-compose.yml").read_text())["video-transcoder"]
        self.dockerfile = strip_comments((REPO / "docker" / "video-transcoder.Dockerfile").read_text())

    def test_compose_runs_it_at_the_server_version_and_only_when_asked(self):
        self.assertIn("image: ghcr.io/slim-m-org/slim-m-video-transcoder:${SLIMM_VERSION:-latest}", self.compose)
        self.assertIn('profiles: ["video-transcoder"]', self.compose)

    def test_it_has_no_way_out_no_volume_and_no_port_on_the_host(self):
        networks = self.compose[self.compose.index("    networks:"):]
        self.assertNotIn("default", networks[:networks.index("aliases")])
        self.assertNotRegex(self.compose, r"\n    (volumes|ports):")

    def test_the_videos_it_works_on_never_reach_a_disk(self):
        self.assertRegex(self.compose, r"tmpfs:\n      - /work:rw,noexec,nosuid,nodev,")
        swap = re.search(r"memswap_limit: (.+)", self.compose).group(1)
        self.assertIn(f"memory: {swap}", self.compose)

    def test_every_base_is_pinned_and_the_last_stage_runs_as_nobody(self):
        bases = re.findall(r"^FROM (\S+)", self.dockerfile, re.M)
        self.assertEqual(len(bases), 3)
        for base in bases:
            self.assertRegex(base, r"@sha256:[0-9a-f]{64}$")
        self.assertIn("USER 65532:65532", self.dockerfile[self.dockerfile.rindex("FROM "):])

    def test_the_source_and_the_notice_are_in_the_image(self):
        final = self.dockerfile[self.dockerfile.rindex("FROM "):]
        self.assertIn("COPY --from=ffmpeg /out/source/ /usr/share/source/", final)
        self.assertIn("docker/video-transcoder-notice.txt", final)

    def test_it_builds_natively_merges_by_digest_and_signs(self):
        self.assertIn("ubuntu-24.04-arm", self.reusable)
        self.assertNotIn("qemu", self.reusable.lower())
        self.assertIn("push-by-digest=true", self.reusable)
        self.assertRegex(self.reusable, r"cosign sign --yes \"\$\{IMAGE\}@")

    def test_a_build_of_main_moves_latest_only_when_no_newer_one_holds_it(self):
        self.assertIn('main-latest-allowed.sh "$IMAGE" "$GITHUB_SHA")" != true ] || tags="$tags main latest"', self.reusable)

    def test_the_release_gives_it_the_server_version_and_publish_paths_publishes_nothing(self):
        self.assertIn("version: ${{ needs.release-please.outputs.server_version }}", job("release", "video-transcoder-image"))
        self.assertIn("publish: false", job("publish-paths", "video-transcoder-image"))
        self.assertIn("video-transcoder-image", job("release", "server-release-ready"))


if __name__ == "__main__":
    unittest.main()
