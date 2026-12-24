# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A client release publishes the web image, and only the web image.

main-builds skips the release commit, so without this the web app reports the
old version until the next merge. A new server image restarts live servers, so
a client release must never reach a server publish job.
"""
import re
import unittest
from pathlib import Path

from test_windows_builds_do_not_run_under_bash import jobs

WORKFLOWS = Path(__file__).resolve().parents[2] / ".github" / "workflows"
RELEASE = jobs((WORKFLOWS / "release.yml").read_text())
CLIENT_WEB = jobs((WORKFLOWS / "client-web-release.yml").read_text())
WEB = (WORKFLOWS / "web-image.yml").read_text()


class ClientReleasePublishesTheWebImageTest(unittest.TestCase):
    def test_a_client_release_builds_the_web_image_at_its_commit(self):
        job = RELEASE["client-web"]
        self.assertIn("client-web-release.yml", job)
        self.assertIn("client_released == 'true'", job)
        self.assertIn("needs.release-please.outputs.client_ref", job)
        image = CLIENT_WEB["client-web-image"]
        self.assertIn("web-image.yml", image)
        self.assertIn("release_latest: true", image)
        self.assertIn("needs.verify-client-web-ci.result == 'success'", image)

    def test_the_client_web_release_publishes_nothing_of_the_server(self):
        self.assertEqual(sorted(CLIENT_WEB), ["client-web-image", "verify-client-web-ci"])
        for name, body in CLIENT_WEB.items():
            with self.subTest(job=name):
                self.assertNotRegex(body, r"slim-m-server|server-image|supervisor|backup-image")

    def test_no_server_publish_job_runs_for_a_client_release(self):
        for name in ("server-image", "server-image-merge", "web-image", "backup-image"):
            with self.subTest(job=name):
                self.assertNotRegex(RELEASE[name], r"client_released|client-v|verify-client")

    def test_the_two_web_calls_in_one_run_do_not_share_artifact_names(self):
        self.assertIn("digest_artifacts: client-web-image-digest", CLIENT_WEB["client-web-image"])
        self.assertNotIn("digest_artifacts", RELEASE["web-image"])
        self.assertNotRegex(WEB, r"(name|pattern): web-image-digest")

    def test_latest_moves_only_after_asking_main(self):
        self.assertIn("release-latest-allowed.sh HEAD FETCH_HEAD scripts/web-image-paths.txt", WEB)
        self.assertNotRegex(CLIENT_WEB["client-web-image"], r"(?m)^\s+(latest|main)$")

    def test_a_release_build_restores_no_layer_cache(self):
        for key in ("cache-from", "cache-to"):
            line = next(l for l in WEB.splitlines() if l.strip().startswith(key + ":"))
            self.assertIn("!inputs.release_latest", line)


if __name__ == "__main__":
    unittest.main()
