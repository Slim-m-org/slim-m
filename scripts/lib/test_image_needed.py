# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""image-needed.sh against a scratch repository and a stand-in `gh`.

The listener and backup images are built so rarely that the newest 25 main-builds
runs can hold no success; their base must come from the tag on GHCR's :latest.
"""
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "image-needed.sh"

FAKE_GH = """#!/usr/bin/env bash
case "$1" in
  api) [[ -n "${FAKE_TAGS:-}" ]] && printf '%s\\n' $FAKE_TAGS || exit 1 ;;
  run) echo '[]' ;;
  *) exit 1 ;;
esac
"""


def git(cwd, *args):
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    out = subprocess.run(
        ["git", "-c", "user.name=t", "-c", "user.email=t@t", *args],
        cwd=cwd, env=env, check=True, capture_output=True, text=True,
    )
    return out.stdout.strip()


class ImageNeededTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        self.repo = root / "repo"
        self.repo.mkdir()
        git(self.repo, "init", "-q")
        (self.repo / "listener.txt").write_text("1")
        git(self.repo, "add", ".")
        git(self.repo, "commit", "-q", "-m", "one")
        self.first = git(self.repo, "rev-parse", "HEAD")
        (self.repo / "listener.txt").write_text("2")
        git(self.repo, "commit", "-q", "-am", "two")
        self.head = git(self.repo, "rev-parse", "HEAD")
        self.bin = root / "bin"
        self.bin.mkdir()
        gh = self.bin / "gh"
        gh.write_text(FAKE_GH)
        gh.chmod(0o755)
        self.out = root / "out"

    def run_script(self, tags="", unknown_is_needed=False):
        env = {
            **os.environ,
            "PATH": f"{self.bin}:{os.environ['PATH']}",
            "GITHUB_OUTPUT": str(self.out),
            "GITHUB_REPOSITORY_OWNER": "Owner",
            "GHCR_PACKAGE": "slim-m-listener",
            "FAKE_TAGS": tags,
        }
        if unknown_is_needed:
            env["NEEDED_IF_UNKNOWN"] = "1"
        subprocess.run(
            ["bash", str(SCRIPT), "listener", "listener-image", self.head, "listener.txt"],
            cwd=self.repo, env=env, check=True, capture_output=True, text=True,
        )
        return self.out.read_text() if self.out.exists() else ""

    def test_a_listener_that_moved_since_the_ghcr_commit_is_needed(self):
        self.assertEqual(self.run_script(f"latest sha-{self.first}"), "listener=true\n")

    def test_a_listener_unchanged_since_the_ghcr_commit_is_not_reported(self):
        self.assertEqual(self.run_script(f"latest sha-{self.head}"), "")

    def test_no_base_anywhere_is_needed_for_a_rarely_built_image(self):
        self.assertEqual(self.run_script("", unknown_is_needed=True), "listener=true\n")

    def test_no_base_anywhere_leaves_the_push_diff_alone_by_default(self):
        self.assertEqual(self.run_script(""), "")


if __name__ == "__main__":
    unittest.main()
