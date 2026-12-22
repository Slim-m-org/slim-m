# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The backup and restore services run the slim-m-backup image, which pins age by checksum and is built like the server image."""
import re
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from config_source import strip_comments  # noqa: E402
from test_compose_hardening import service_blocks  # noqa: E402

REPO = Path(__file__).resolve().parents[2]
COMPOSE = (REPO / "docker-compose.yml").read_text()
DOCKERFILE = (REPO / "docker" / "backup.Dockerfile").read_text()
WORKFLOWS = REPO / ".github" / "workflows"
IMAGE = "ghcr.io/slim-m-org/slim-m-backup:"


def image_of(service):
    return re.search(r"^\s+image:\s*(\S+)", service_blocks(COMPOSE)[service], re.M).group(1)


class ComposeUsesTheImageTest(unittest.TestCase):
    def test_backup_and_restore_run_the_backup_image_at_the_server_version(self):
        for service in ("backup", "restore"):
            self.assertTrue(image_of(service).startswith(IMAGE), service)
            self.assertIn("${SLIMM_VERSION:-", image_of(service), service)

    def test_neither_service_runs_a_bare_python_image_any_more(self):
        self.assertNotIn("python:3", strip_comments(COMPOSE))

    def test_the_backup_service_reads_the_recipient_path_from_the_environment(self):
        self.assertIn("SLIMM_BACKUP_AGE_RECIPIENTS", service_blocks(COMPOSE)["backup"])

    def test_the_operator_age_files_are_mounted_read_only_where_each_service_needs_them(self):
        for service in ("backup", "restore", "litestream"):
            self.assertIn(":/age:ro", service_blocks(COMPOSE)[service], service)


class DockerfileTest(unittest.TestCase):
    def test_age_is_fetched_by_checksum_for_both_architectures(self):
        code = strip_comments(DOCKERFILE)
        adds = re.findall(r"ADD --checksum=sha256:([0-9a-f]{64}) \\\s*(\S+)", code)

        self.assertEqual(len(adds), 2)
        self.assertEqual(len({digest for digest, _ in adds}), 2)
        arches = sorted(re.search(r"linux-(amd64|arm64)\.tar\.gz$", url).group(1) for _, url in adds)
        self.assertEqual(arches, ["amd64", "arm64"])
        versions = {re.search(r"/download/(v[0-9.]+)/age-\1-", url).group(1) for _, url in adds}
        self.assertEqual(len(versions), 1, "both architectures must pin the same age release")

    def test_the_base_image_is_pinned_by_digest(self):
        self.assertRegex(DOCKERFILE, r"ARG PYTHON=python@sha256:[0-9a-f]{64}")

    def test_the_final_stage_ships_age_and_age_keygen_only(self):
        self.assertIn("COPY --from=age /out/age /out/age-keygen /usr/local/bin/", DOCKERFILE)


class WorkflowTest(unittest.TestCase):
    def setUp(self):
        self.reusable = (WORKFLOWS / "backup-image.yml").read_text()

    def test_it_builds_natively_per_architecture_with_no_qemu(self):
        self.assertIn("ubuntu-24.04-arm", self.reusable)
        self.assertIn("platforms: linux/${{ matrix.arch }}", self.reusable)
        self.assertNotIn("qemu", self.reusable.lower())
        self.assertIn("file: docker/backup.Dockerfile", self.reusable)

    def test_it_merges_by_digest_and_signs_keyless(self):
        self.assertIn("push-by-digest=true", self.reusable)
        self.assertIn("docker buildx imagetools create", self.reusable)
        self.assertRegex(self.reusable, r"cosign sign --yes \"\$\{IMAGE\}@")
        self.assertIn("id-token: write", self.reusable)

    def test_main_builds_release_and_publish_paths_all_call_it(self):
        for name in ("main-builds", "release", "publish-paths"):
            text = (WORKFLOWS / f"{name}.yml").read_text()
            self.assertIn("uses: ./.github/workflows/backup-image.yml", text, name)

    def test_the_release_tags_it_with_the_server_version_compose_asks_for(self):
        text = (WORKFLOWS / "release.yml").read_text()
        job = text[text.index("  backup-image:"):]
        self.assertIn("version: ${{ needs.release-please.outputs.server_version }}", job.split("\n\n")[0])

    def test_a_rerun_of_an_old_run_cannot_move_main_and_latest_back(self):
        text = (WORKFLOWS / "main-builds.yml").read_text()
        gate = text[text.index("  backup-latest:"):text.index("  backup-image:")]
        self.assertIn("main-latest-allowed.sh", gate)
        self.assertIn("slim-m-backup", gate)
        job = text[text.index("  backup-image:"):]
        self.assertIn("needs: [changes, backup-latest]", job)
        self.assertNotRegex(job, r"(?m)^        (main|latest)$")

    def test_a_failed_web_check_does_not_hold_back_the_backup_image(self):
        text = (WORKFLOWS / "release.yml").read_text()
        job = text[text.index("  backup-image:"):].split("\n\n")[0]
        self.assertIn("verify-server-ci", job)
        self.assertNotIn("verify-web-ci", job)


if __name__ == "__main__":
    unittest.main()
