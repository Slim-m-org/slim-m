# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Serves the e2e web bundle with the production nginx security headers.

The headers are read from docker/web-security-headers.conf, so every e2e
scenario runs under the CSP the shipped web image sends.
"""

import functools
import http.server
import re
import sys
from pathlib import Path

import e2e_voice_quality_js
import e2e_xp_js

# The audio taps' worklet modules: a CSP of script-src 'self' refuses a blob worklet.
TAP_MODULES = {
    "/__e2e/vq-tap.js": e2e_voice_quality_js.TAP_WORKLET,
    "/__e2e/xp-tap.js": e2e_xp_js.TAP_WORKLET,
}

# GET /__e2e/lose/<file>/<count> refuses the next <count> requests for <file>, as a bad connection would.
_LOSE = re.compile(r"^/__e2e/lose/([\w.-]+)/(\d+)$")

# The build id scripts/e2e-stack.sh compiles into the bundle; GET /__e2e/build/<id> serves it as another build from then on.
BUILD_PLACEHOLDER = b"e2e-web-build"
_BUILD = re.compile(r"^/__e2e/build/([\w.-]+)$")
_ENTRY = "/main.dart.js"

LOOPBACK = "127.0.0.1"
HEADERS_CONF = Path(__file__).resolve().parents[2] / "docker" / "web-security-headers.conf"
_ADD_HEADER = re.compile(r'^\s*add_header\s+(\S+)\s+"([^"]*)"')


def parse_headers(text):
    """The (name, value) pairs of every add_header line, comments skipped."""
    pairs = []
    for line in text.splitlines():
        match = _ADD_HEADER.match(line)
        if match:
            pairs.append((match.group(1), match.group(2)))
    return pairs


def _handler(directory, headers):
    to_lose = {}
    deployed = {}

    class Handler(http.server.SimpleHTTPRequestHandler):
        def end_headers(self):
            if self.path.split("?", 1)[0] == _ENTRY:
                self.send_header("Cache-Control", "no-cache")
            for name, value in headers:
                self.send_header(name, value)
            super().end_headers()

        def do_GET(self):
            path = self.path.split("?", 1)[0]
            if lose := _LOSE.match(path):
                to_lose[lose.group(1)] = int(lose.group(2))
                self.send_response(204)
                return self.end_headers()
            if build := _BUILD.match(path):
                return self._deploy(build.group(1).encode())
            name = path.rsplit("/", 1)[1]
            if to_lose.get(name, 0) > 0:
                to_lose[name] -= 1
                return self.send_error(503)
            if path == _ENTRY and "build" in deployed:
                return self._send_script(deployed["bundle"].replace(BUILD_PLACEHOLDER, deployed["build"]))
            module = TAP_MODULES.get(path)
            if module is None:
                return super().do_GET()
            self._send_script(module.encode())

        def _deploy(self, build):
            deployed["bundle"] = Path(directory, _ENTRY[1:]).read_bytes()
            if BUILD_PLACEHOLDER not in deployed["bundle"]:
                return self.send_error(409, "the bundle was built without its e2e build id")
            deployed["build"] = build
            self.send_response(204)
            self.end_headers()

        def _send_script(self, body):
            self.send_response(200)
            self.send_header("Content-Type", "text/javascript")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args):
            pass

    return functools.partial(Handler, directory=directory)


def make_server(port, directory):
    """A server for [directory] on loopback; the bundle is a throwaway, not something to offer the LAN."""
    headers = parse_headers(HEADERS_CONF.read_text())
    if not headers:
        sys.exit(f"no add_header lines in {HEADERS_CONF}")
    return http.server.ThreadingHTTPServer((LOOPBACK, port), _handler(directory, headers))


def main(argv):
    make_server(int(argv[1]), argv[2]).serve_forever()


if __name__ == "__main__":
    main(sys.argv)
