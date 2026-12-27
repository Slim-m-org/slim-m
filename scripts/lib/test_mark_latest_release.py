# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Latest stays on the newest client release that has its downloads, whatever was published since."""
import importlib.util
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("latest", ROOT / "scripts/mark-latest-release.py")
latest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(latest)


def release(tag, assets=None, **flags):
    version = tag.removeprefix("client-v")
    names = [name.format(v=version) for name in latest.NEEDED] if assets is None else assets
    return {
        "tag_name": tag,
        "draft": False,
        "prerelease": False,
        "assets": [{"name": name, "state": "uploaded"} for name in names],
        **flags,
    }


class NewestCompleteClientTest(unittest.TestCase):
    def test_server_and_schema_releases_are_never_latest(self):
        found = latest.newest_complete_client(
            [release("schema-v9.0.0", []), release("server-v9.0.0"), release("client-v0.9.0")]
        )
        self.assertEqual(found, "client-v0.9.0")

    def test_versions_compare_as_numbers(self):
        found = latest.newest_complete_client(
            [release("client-v0.9.0"), release("client-v0.167.0"), release("client-v0.27.0")]
        )
        self.assertEqual(found, "client-v0.167.0")

    def test_a_release_still_uploading_leaves_the_one_before(self):
        early = release("client-v0.168.0", ["slim-m-client-android-arm64-v8a.apk"])
        running = release("client-v0.169.0")
        running["assets"][0]["state"] = "starter"
        found = latest.newest_complete_client([early, running, release("client-v0.167.0")])
        self.assertEqual(found, "client-v0.167.0")

    def test_drafts_and_prereleases_are_passed_over(self):
        found = latest.newest_complete_client(
            [release("client-v2.0.0", draft=True), release("client-v1.0.0", prerelease=True)]
        )
        self.assertIsNone(found)


class WorkflowsAssertLatestTest(unittest.TestCase):
    def test_it_runs_after_any_release_and_after_the_client_files(self):
        workflows = ROOT / ".github/workflows"
        own = (workflows / "latest-release.yml").read_text()
        self.assertIn("types: [published]", own)
        self.assertIn("scripts/mark-latest-release.py", own)
        sums = (workflows / "client-checksums.yml").read_text()
        self.assertIn("uses: ./.github/workflows/latest-release.yml", sums)


if __name__ == "__main__":
    unittest.main()
