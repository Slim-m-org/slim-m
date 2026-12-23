# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The e2e web server sends the same security headers as the web image."""

import http.server
import unittest

import e2e_web_server


class ParseHeaders(unittest.TestCase):
    def test_reads_every_add_header_and_skips_comments(self):
        text = '# add_header X-Ignored "no"\nadd_header A "1" always;\n  add_header B "two words";\n'
        self.assertEqual(e2e_web_server.parse_headers(text), [("A", "1"), ("B", "two words")])

    def test_the_shipped_conf_carries_csp_and_frame_protection(self):
        names = dict(e2e_web_server.parse_headers(e2e_web_server.HEADERS_CONF.read_text()))
        self.assertIn("frame-ancestors 'none'", names["Content-Security-Policy"])
        self.assertEqual(names["X-Content-Type-Options"], "nosniff")

    def test_a_download_frame_may_load_from_any_https_server(self):
        names = dict(e2e_web_server.parse_headers(e2e_web_server.HEADERS_CONF.read_text()))
        frame_src = [d for d in names["Content-Security-Policy"].split(";") if d.strip().startswith("frame-src")]
        self.assertEqual(len(frame_src), 1)
        self.assertIn("https:", frame_src[0].split())


class BindsToLoopback(unittest.TestCase):
    def test_the_server_listens_on_loopback_only(self):
        import tempfile

        with tempfile.TemporaryDirectory() as directory:
            server = e2e_web_server.make_server(0, directory)
            self.addCleanup(server.server_close)
            self.assertEqual(server.server_address[0], "127.0.0.1")


class ServesTheTapWorklets(unittest.TestCase):
    def test_a_tap_module_is_served_same_origin_under_the_page_csp(self):
        import threading
        import urllib.request
        import tempfile

        with tempfile.TemporaryDirectory() as directory:
            server = http.server.ThreadingHTTPServer(
                ("127.0.0.1", 0), e2e_web_server._handler(directory, [("X-Test", "1")]))
            self.addCleanup(server.server_close)
            threading.Thread(target=server.serve_forever, daemon=True).start()
            self.addCleanup(server.shutdown)
            base = f"http://127.0.0.1:{server.server_address[1]}"
            for path, source in e2e_web_server.TAP_MODULES.items():
                with urllib.request.urlopen(base + path) as response:
                    self.assertEqual(response.headers["Content-Type"], "text/javascript")
                    self.assertEqual(response.read().decode(), source)
            self.assertIn("registerProcessor", e2e_web_server.TAP_MODULES["/__e2e/vq-tap.js"])

    def test_the_pages_load_the_modules_by_path_not_from_a_blob(self):
        import e2e_voice_quality_js
        import e2e_xp_js

        for js, path in ((e2e_voice_quality_js.COLLECT, "/__e2e/vq-tap.js"), (e2e_xp_js.TAP, "/__e2e/xp-tap.js")):
            self.assertIn(f"addModule('{path}')", js)
            self.assertNotIn("createObjectURL", js)


class LosesADownload(unittest.TestCase):
    def test_only_the_named_file_is_refused_and_only_that_many_times(self):
        import tempfile
        import threading
        import urllib.error
        import urllib.request
        from pathlib import Path

        with tempfile.TemporaryDirectory() as directory:
            for name in ("a.wasm", "b.wasm"):
                Path(directory, name).write_text(name)
            server = e2e_web_server.make_server(0, directory)
            self.addCleanup(server.server_close)
            threading.Thread(target=server.serve_forever, daemon=True).start()
            self.addCleanup(server.shutdown)
            base = f"http://127.0.0.1:{server.server_address[1]}"

            def status(path):
                try:
                    with urllib.request.urlopen(base + path) as response:
                        return response.status
                except urllib.error.HTTPError as error:
                    error.close()
                    return error.code

            self.assertEqual(status("/a.wasm"), 200)
            self.assertEqual(status("/__e2e/lose/a.wasm/2"), 204)
            self.assertEqual(status("/b.wasm"), 200)
            self.assertEqual([status("/a.wasm") for _ in range(3)], [503, 503, 200])


class ServesAnotherBuild(unittest.TestCase):
    def _serve(self, bundle):
        import tempfile
        import threading
        from pathlib import Path

        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        Path(directory.name, "main.dart.js").write_bytes(bundle)
        server = e2e_web_server.make_server(0, directory.name)
        self.addCleanup(server.server_close)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.shutdown)
        return f"http://127.0.0.1:{server.server_address[1]}"

    def test_a_deploy_changes_the_build_id_in_the_bundle_and_nothing_else(self):
        import urllib.request

        base = self._serve(b"run('" + e2e_web_server.BUILD_PLACEHOLDER + b"')")
        for build in ("one", "two"):
            urllib.request.urlopen(f"{base}/__e2e/build/{build}").close()
            with urllib.request.urlopen(f"{base}/main.dart.js?v=1") as response:
                self.assertEqual(response.headers["Cache-Control"], "no-cache")
                self.assertEqual(response.read().decode(), f"run('{build}')")

    def test_a_bundle_without_the_id_refuses_a_deploy(self):
        import urllib.error
        import urllib.request

        base = self._serve(b"run('')")
        with self.assertRaises(urllib.error.HTTPError) as refused:
            urllib.request.urlopen(f"{base}/__e2e/build/one")
        refused.exception.close()
        self.assertEqual(refused.exception.code, 409)

    def test_every_e2e_build_command_compiles_the_id_in(self):
        scripts = e2e_web_server.HEADERS_CONF.parents[1] / "scripts"
        define = f"--dart-define=SLIMM_WEB_BUILD={e2e_web_server.BUILD_PLACEHOLDER.decode()}"
        for name in ("e2e-stack.sh", "e2e-parallel.sh", "e2e-playwright-parallel.sh"):
            builds = [line for line in (scripts / name).read_text().splitlines()
                      if "flutter build web" in line and not line.lstrip().startswith("#")]
            self.assertTrue(builds, name)
            for line in builds:
                self.assertIn(define, line)


if __name__ == "__main__":
    unittest.main()
