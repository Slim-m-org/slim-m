# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The web image's merge job asks again, right before tagging, whether :latest may move."""
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "drop-stale-latest-tags.sh"


class DropStaleLatestTagsTest(unittest.TestCase):
    def tags(self, allowed, given):
        with tempfile.TemporaryDirectory() as temp:
            shutil.copy(SCRIPT, temp)
            (Path(temp) / "main-latest-allowed.sh").write_text(f"echo {allowed}\n")
            done = subprocess.run(["bash", f"{temp}/{SCRIPT.name}", "ghcr.io/o/slim-m-web", "a" * 40],
                                  input=given, capture_output=True, text=True, check=True)
        return done.stdout.split()

    def test_a_stale_commit_keeps_only_its_own_tag(self):
        self.assertEqual(self.tags("false", "sha-x\nmain\nlatest\n"), ["sha-x"])

    def test_a_current_commit_keeps_every_tag(self):
        self.assertEqual(self.tags("true", "sha-x\nmain\nlatest\n"), ["sha-x", "main", "latest"])

    def test_tags_without_latest_are_not_asked_about(self):
        self.assertEqual(self.tags("false", "0.1.0\n"), ["0.1.0"])

    def test_the_merge_job_asks_before_it_tags(self):
        text = (ROOT / ".github" / "workflows" / "web-image.yml").read_text()
        ask = text.index('drop-stale-latest-tags.sh "$IMAGE" "$COMMIT"')
        self.assertLess(text.index("release-latest-allowed.sh HEAD"), ask)
        self.assertLess(ask, text.index("imagetools create"))


if __name__ == "__main__":
    unittest.main()
