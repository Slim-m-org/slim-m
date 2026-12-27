# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A server release stays a pre-release until everything a self-hoster pulls is published.

release-please cuts the release about 40 minutes before the images exist. See
docs/ci.md, "server-release-ready".
"""

import json
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
RELEASE = (ROOT / ".github/workflows/release.yml").read_text()
READY = "server-release-ready"


def read_json(name):
    return json.loads((ROOT / name).read_text())


def jobs():
    body = RELEASE.split("\njobs:\n", 1)[1]
    parts = re.split(r"^  ([A-Za-z0-9_-]+):\n", body, flags=re.M)
    return dict(zip(parts[1::2], parts[2::2]))


def needs(block):
    found = re.search(r"^    needs: \[(.*)\]$", block, re.M)
    return [n.strip() for n in found.group(1).split(",")] if found else []


class ServerReleaseIsHeldTest(unittest.TestCase):
    def test_only_the_server_release_is_born_a_pre_release(self):
        server = read_json("release-please-config.server.json")["packages"]
        client = read_json("release-please-config.client.json")
        self.assertIs(server["crates/slimm-server"]["prerelease"], True)
        self.assertNotIn("prerelease", server["."])
        self.assertNotIn('"prerelease"', json.dumps(client))

    def test_the_server_is_still_below_1_0(self):
        version = read_json(".release-please-manifest.server.json")["crates/slimm-server"]
        self.assertEqual(
            version.split(".")[0],
            "0",
            "release-please honours `prerelease` only below 1.0 (or on a -rc version); "
            "mark the server release another way before relying on it again",
        )

    def test_the_mark_comes_off_only_after_every_job_that_publishes_the_version(self):
        all_jobs = jobs()
        publishing = {
            name
            for name, block in all_jobs.items()
            if re.search(r"outputs\.server_(ref|tag|version)", block)
            and not name.startswith("verify-")
            and name != READY
        }
        self.assertIn("server-image", publishing)
        waited, queue = set(), needs(all_jobs[READY])
        while queue:
            name = queue.pop()
            if name not in waited:
                waited.add(name)
                queue += needs(all_jobs[name])
        self.assertEqual(publishing - waited, set())

    def test_a_failed_or_cancelled_build_leaves_the_mark(self):
        self.assertNotRegex(jobs()[READY], r"(?m)^    if:")

    def test_taking_the_mark_off_does_not_take_latest_from_the_client(self):
        workflow = (ROOT / f".github/workflows/{READY}.yml").read_text()
        self.assertIn("--prerelease=false --latest=false", workflow)


if __name__ == "__main__":
    unittest.main()
