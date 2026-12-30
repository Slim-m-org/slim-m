# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A damaged sqlite3mc download is fetched again, and a wrong hash is never kept."""
import contextlib
import hashlib
import http.server
import importlib.util
import io
import os
import re
import subprocess
import tempfile
import threading
import unittest
from pathlib import Path
from unittest.mock import patch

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

    def test_a_download_that_never_arrives_is_not_a_wrong_hash(self):
        source = Source(OSError("reset"))
        with self.assertRaises(fetch_sqlite.DownloadUnavailable):
            self.install(source)

    def test_a_wrong_hash_among_failures_stays_a_wrong_hash(self):
        source = Source(b"damaged", OSError("reset"))
        with self.assertRaises(fetch_sqlite.DownloadFailed) as raised:
            self.install(source)
        self.assertNotIsInstance(raised.exception, fetch_sqlite.DownloadUnavailable)

    def test_a_body_shorter_than_its_content_length_is_tried_again(self):
        bodies = [GOOD[:3], GOOD]

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(200)
                self.send_header("Content-Length", str(len(GOOD)))
                self.end_headers()
                self.wfile.write(bodies.pop(0))

            def log_message(self, *_args):
                pass

        server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
        self.addCleanup(server.server_close)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.shutdown)
        url = f"http://127.0.0.1:{server.server_port}/lib"
        with contextlib.redirect_stdout(io.StringIO()), patch.dict(os.environ, {"no_proxy": "127.0.0.1"}):
            fetch_sqlite.install(url, GOOD_HASH, self.target, sleep=lambda _: None)
        self.assertEqual(self.target.read_bytes(), GOOD)
        self.assertEqual(bodies, [])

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


class MainTest(unittest.TestCase):
    def run_main(self, error):
        with patch.object(fetch_sqlite.subprocess, "run"), \
                patch.object(fetch_sqlite, "package_dir"), \
                patch.object(fetch_sqlite.Path, "read_text", return_value=""), \
                patch.object(fetch_sqlite, "install_all", side_effect=error), \
                patch.dict(os.environ, {"RUNNER_OS": "Linux"}), \
                contextlib.redirect_stdout(io.StringIO()) as out:
            return fetch_sqlite.main(), out.getvalue()

    def test_an_unreachable_download_warns_and_lets_the_build_go_on(self):
        code, log = self.run_main(fetch_sqlite.DownloadUnavailable("gone"))
        self.assertEqual(code, 0)
        self.assertIn("::warning::gone", log)

    def test_a_wrong_hash_fails_the_step(self):
        code, log = self.run_main(fetch_sqlite.DownloadFailed("bad"))
        self.assertEqual(code, 1)
        self.assertIn("::error::bad", log)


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
        self.assertNotIn("inputs.cache", step)

    def test_only_the_web_build_skips_it(self):
        skipped = [p.name for p in ROOT.glob(".github/workflows/*.yml") if "sqlite: 'false'" in p.read_text()]
        self.assertEqual(skipped, ["client-ci.yml"])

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


class ResolvePackagesTest(unittest.TestCase):
    def resolve(self, *answers):
        with patch.object(fetch_sqlite.subprocess, "run", side_effect=answers) as run, \
                contextlib.redirect_stdout(io.StringIO()):
            try:
                fetch_sqlite.resolve_packages("flutter", lambda _: None)
            finally:
                self.runs = run.call_args_list

    def test_a_stalled_fetch_is_given_up_and_tried_again(self):
        self.resolve(subprocess.CalledProcessError(69, "flutter"), None)
        self.assertEqual(len(self.runs), 2)
        for call in self.runs:
            self.assertGreater(int(call.kwargs["env"]["GIT_HTTP_LOW_SPEED_LIMIT"]), 0)
            self.assertLessEqual(int(call.kwargs["env"]["GIT_HTTP_LOW_SPEED_TIME"]), 120)
            self.assertIn("PATH", call.kwargs["env"])

    def test_it_fails_after_the_last_attempt(self):
        answers = [subprocess.CalledProcessError(65, "flutter")] * fetch_sqlite.ATTEMPTS
        with self.assertRaises(subprocess.CalledProcessError):
            self.resolve(*answers)
        self.assertEqual(len(self.runs), fetch_sqlite.ATTEMPTS)


if __name__ == "__main__":
    unittest.main()
