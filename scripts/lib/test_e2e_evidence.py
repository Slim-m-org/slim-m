# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The evidence saved when a browser stops answering."""
import io
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import e2e_client  # noqa: E402
import e2e_evidence  # noqa: E402
from e2e_abort import BrowserDead  # noqa: E402

PORT = 1


class Silent:
    def send(self, _):
        pass

    def settimeout(self, _):
        pass

    def recv(self):
        raise TimeoutError("Connection timed out")


class Queued(Silent):
    def __init__(self, frames):
        self.frames = list(frames)

    def recv(self):
        return json.dumps(self.frames.pop(0)) if self.frames else super().recv()


def console(text):
    return {"method": "Runtime.consoleAPICalled",
            "params": {"type": "log", "args": [{"value": text}]}}


def reply(targets):
    return mock.patch.object(e2e_evidence.e2e_api, "urlopen",
                             lambda *a, **k: io.BytesIO(json.dumps(targets).encode()))


class EvidenceTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = tmp.name
        self.shots = os.path.join(tmp.name, "shots")
        self.out = os.path.join(self.shots, e2e_evidence.FOLDER)
        for patch in (mock.patch.object(e2e_evidence, "_collected", False),
                      mock.patch.object(e2e_evidence, "_CLIENTS", set()),
                      mock.patch.object(e2e_evidence, "SAMPLE_SECONDS", 0.3),
                      mock.patch.object(e2e_client, "_shots_dir", self.shots),
                      mock.patch.dict(os.environ, {"E2E_WORK": self.work})):
            patch.start()
            self.addCleanup(patch.stop)

    def client(self, name, socket, port=PORT):
        c = e2e_client.Client(name, port)
        c._ws = socket
        return c

    def read(self, name):
        with open(os.path.join(self.out, name), encoding="utf-8") as fh:
            return fh.read()

    def test_a_dead_browser_leaves_logs_consoles_targets_and_threads(self):
        spin = subprocess.Popen(
            [sys.executable, "-c", "while True: pass", f"--remote-debugging-port={PORT}"])
        self.addCleanup(spin.wait)
        self.addCleanup(spin.kill)
        with open(os.path.join(self.work, "chrome-quiet.log"), "w", encoding="utf-8") as fh:
            fh.write("gpu process crashed\n")
        dead = self.client("quiet", Silent())
        dead._log.append("error it froze")
        other = self.client("carol", Queued([console("still queued")]), port=2)

        with reply([{"id": "A", "type": "page", "title": "slim-m", "url": "http://x/#/a"}]):
            with self.assertRaises(BrowserDead):
                dead.send("Runtime.evaluate")

        self.assertIn("error it froze", self.read("console-quiet.log"))
        self.assertIn("still queued", self.read("console-carol.log"))
        self.assertIn("gpu process crashed", self.read("browser-quiet.log"))
        self.assertEqual(json.loads(self.read("targets-quiet.json"))[0]["type"], "page")
        threads = self.read("processes-quiet.txt")
        self.assertIn(f"pid {spin.pid} state R", threads)
        self.assertIn(f"tid {spin.pid} R", threads)
        self.assertFalse(os.path.exists(os.path.join(self.out, "errors.txt")))
        self.assertEqual(other.port, 2)

    def test_a_step_that_hangs_is_given_up_on_at_the_limit(self):
        dead = self.client("quiet", Silent())
        with mock.patch.object(e2e_evidence, "_targets", lambda *a: time.sleep(30)):
            began = time.time()
            e2e_evidence.collect(dead, [dead], self.out, self.work, budget=0.5)
        self.assertLess(time.time() - began, 3)
        self.assertTrue(os.path.exists(os.path.join(self.out, "console-quiet.log")))

    def test_a_failing_step_is_noted_and_the_later_ones_still_run(self):
        dead = self.client("quiet", Silent())
        with mock.patch.object(e2e_evidence, "_targets", side_effect=OSError("refused")):
            e2e_evidence.collect(dead, [dead], self.out, self.work)
        self.assertIn("targets: OSError: refused", self.read("errors.txt"))
        self.assertIn("the browser is gone", self.read("processes-quiet.txt"))

    def test_a_collector_that_fails_outright_keeps_the_original_error(self):
        dead = self.client("quiet", Silent())
        with mock.patch.object(e2e_evidence, "collect", side_effect=RuntimeError("disk full")):
            with self.assertRaises(BrowserDead) as caught:
                dead.send("Runtime.evaluate")
        self.assertIn("quiet's browser stopped answering Runtime.evaluate", str(caught.exception))
        self.assertIsInstance(caught.exception.__cause__, TimeoutError)

    def test_only_the_first_dead_browser_is_collected(self):
        dead = self.client("quiet", Silent())
        with mock.patch.object(e2e_evidence, "collect") as collect:
            for _ in range(2):
                with self.assertRaises(BrowserDead):
                    dead.send("Runtime.evaluate")
        collect.assert_called_once()

    def test_no_secret_reaches_the_folder(self):
        lines = [
            "GET http://h/ws?ticket=s3cretA failed",
            "open http://h/#/reset?code=s3cretB",
            "Authorization: Bearer s3cretCs3cretC",
            '{"password": "s3cretD", "refresh_token":"s3cretE"}',
            "sent Bearer s3cretFs3cretF",
            "jwt eyJzM2NyZXRH.eyJzM2NyZXRH.s3cretG",
            "wss://bob:s3cretH@h/rtc",
            "typed hunter2-s3cretI into the field",
        ]
        dead = self.client("quiet", Silent())
        dead.credentials = ("alice", "hunter2-s3cretI")
        dead._log.extend(lines)
        with open(os.path.join(self.work, "chrome-quiet.log"), "w", encoding="utf-8") as fh:
            fh.write("\n".join(lines))
        with reply([{"type": "page", "url": "http://h/join?invite=s3cretJ"}]):
            e2e_evidence.collect(dead, [dead], self.out, self.work)
        for name in os.listdir(self.out):
            self.assertNotIn("s3cret", self.read(name), name)
        self.assertIn("http://h/ws?<redacted> failed", self.read("console-quiet.log"))


if __name__ == "__main__":
    unittest.main()
