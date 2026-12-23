# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A damaged sqlite3mc download is fetched again, and a wrong hash is never kept."""
import contextlib
import hashlib
import importlib.util
import io
import re
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ACTION = ROOT / ".github" / "actions" / "native-hooks-cache"

spec = importlib.util.spec_from_file_location("fetch_sqlite", ACTION / "fetch_sqlite.py")
fetch_sqlite = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fetch_sqlite)

GOOD = b"library"
GOOD_HASH = hashlib.sha256(GOOD).hexdigest()


class Source:
    def __init__(self, *answers):
        self.answers = list(answers)
        self.urls = []

    def __call__(self, url):
        self.urls.append(url)
        answer = self.answers.pop(0) if len(self.answers) > 1 else self.answers[0]
        if isinstance(answer, Exception):
            raise answer
        return answer


class InstallTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.shared = Path(temp.name)
        self.target = self.shared / "download" / "libsqlite3mc.so"

    def install(self, source):
        with contextlib.redirect_stdout(io.StringIO()) as out:
            fetch_sqlite.install("https://example/lib", GOOD_HASH, self.target, source, lambda _: None)
        return out.getvalue()

    def test_a_damaged_file_is_fetched_again(self):
        source = Source(b"damaged", GOOD)
        log = self.install(source)
        self.assertEqual(self.target.read_bytes(), GOOD)
        self.assertEqual(len(source.urls), 2)
        self.assertIn("::warning::", log)

    def test_a_dropped_connection_is_tried_again(self):
        self.install(Source(OSError("reset"), GOOD))
        self.assertEqual(self.target.read_bytes(), GOOD)

    def test_a_hash_wrong_every_time_fails_and_keeps_nothing(self):
        source = Source(b"damaged")
        with self.assertRaisesRegex(fetch_sqlite.DownloadFailed, "expected " + GOOD_HASH):
            self.install(source)
        self.assertEqual(len(source.urls), fetch_sqlite.ATTEMPTS)
        self.assertEqual(list(self.shared.rglob("*")), [])

    def test_a_restored_file_that_matches_is_not_fetched(self):
        self.install(Source(GOOD))
        source = Source(GOOD)
        self.install(source)
        self.assertEqual(source.urls, [])

    def test_a_restored_file_that_does_not_match_is_replaced(self):
        self.target.parent.mkdir()
        self.target.write_bytes(b"stale")
        self.install(Source(GOOD))
        self.assertEqual(self.target.read_bytes(), GOOD)


class LayoutTest(unittest.TestCase):
    def test_files_land_where_the_hook_looks(self):
        names = [fetch_sqlite.asset_name(t) for targets in fetch_sqlite.ASSETS.values() for t in targets]
        listed = "".join(f"  '{n}': '{GOOD_HASH}',\n" for n in names)
        source = f"const String? releaseTag = 'sqlite3-9.9.9';\nconst m = {{\n{listed}}};\n"
        with tempfile.TemporaryDirectory() as temp:
            for os_name, library in (("Linux", "libsqlite3mc.so"), ("Windows", "sqlite3mc.dll"), ("macOS", "libsqlite3mc.dylib")):
                fetch = Source(GOOD)
                shared = Path(temp) / os_name
                fetch_sqlite.install_all(os_name, source, shared, fetch, lambda _: None)
                self.assertEqual((shared / f"download-{GOOD_HASH[:8]}" / library).read_bytes(), GOOD)
                self.assertTrue(all("/sqlite3-9.9.9/" in url for url in fetch.urls))

    def test_asset_names_are_the_release_ones(self):
        self.assertEqual(fetch_sqlite.asset_name("x64.linux"), "libsqlite3mc.x64.linux.so")
        self.assertEqual(fetch_sqlite.asset_name("x64.windows"), "sqlite3mc.x64.windows.dll")
        self.assertEqual(fetch_sqlite.asset_name("arm64.ios_sim"), "libsqlite3mc.arm64.ios_sim.dylib")

    def test_the_client_still_asks_for_sqlite3mc(self):
        self.assertIn("source: sqlite3mc", (ROOT / "client" / "pubspec.yaml").read_text())

    def test_the_cache_action_runs_it_even_with_the_cache_off(self):
        steps = (ACTION / "action.yml").read_text().split("\n    - ")
        step = next(s for s in steps if "fetch_sqlite.py" in s)
        self.assertNotIn("if:", step)

    def test_every_caller_sets_up_flutter_first(self):
        callers = 0
        for path in [*ROOT.glob(".github/workflows/*.yml"), *ROOT.glob(".github/actions/*/action.yml")]:
            text = path.read_text()
            body = text.split("\njobs:\n")[-1]
            for job in re.split(r"(?m)^  (?=[A-Za-z0-9_-]+:\s*$)", body):
                use = job.find("uses: ./.github/actions/native-hooks-cache")
                if use < 0:
                    continue
                callers += 1
                with self.subTest(file=path.name, job=job.split(":")[0]):
                    self.assertIn("subosito/flutter-action", job[:use])
        self.assertGreater(callers, 10)


if __name__ == "__main__":
    unittest.main()
