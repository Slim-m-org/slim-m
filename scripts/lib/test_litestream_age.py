# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Litestream stays on 0.3.x, and the sidecar keeps an age replica from mixing with a plain one.

`deploy/litestream/sidecar.sh` runs against a fake `litestream` that answers `generations` and `restore`.
"""
from __future__ import annotations

import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from config_source import strip_comments  # noqa: E402
from test_compose_hardening import service_blocks  # noqa: E402

REPO = Path(__file__).resolve().parents[2]
SIDECAR = REPO / "deploy" / "litestream" / "sidecar.sh"
COMPOSE = (REPO / "docker-compose.yml").read_text()
README = (REPO / "deploy" / "README.md").read_text()

FAKE = """#!/bin/sh
echo "$@" >> "$FAKE_CALLS"
case "$1" in
generations) cat "$FAKE_TABLE" ;;
restore) [ "${FAKE_RESTORE_FAILS:-}" = 1 ] && { echo "decrypt: age: unexpected intro" >&2; exit 1; }
         : > "$FAKE_PROBE" ;;
replicate) echo "replicating with $2 $3" >> "$FAKE_CALLS"; env | grep '^LITESTREAM_AGE_' >> "$FAKE_CALLS" || true ;;
esac
"""
ROW = "s3    aaaa  1s  2026-11-09T21:00:00Z  2026-11-09T21:29:14Z\n"


class LitestreamPinTest(unittest.TestCase):
    def test_the_image_stays_on_0_3_x_pinned_by_digest(self):
        image = re.search(r"^\s+image:\s*(litestream/litestream:\S+)", service_blocks(COMPOSE)["litestream"], re.M).group(1)

        self.assertRegex(image, r"^litestream/litestream:0\.3\.\d+@sha256:[0-9a-f]{64}$")

    def test_the_pin_is_explained_beside_it_and_in_the_readme(self):
        beside = COMPOSE[COMPOSE.index("  litestream:"):COMPOSE.index("image: litestream/litestream")]

        self.assertIn("0.3.x", beside)
        self.assertIn("age", beside)
        self.assertIn("0.3.x", README)
        self.assertIn("last", README[README.index("held on the 0.3.x line"):][:600])

    def test_the_age_config_nests_age_under_the_replica(self):
        text = strip_comments((REPO / "deploy" / "litestream" / "litestream-age.yml").read_text())

        self.assertRegex(text, r"(?m)^        age:\n          recipients: \[\$\{LITESTREAM_AGE_RECIPIENTS\}\]\n          identities: \[\$\{LITESTREAM_AGE_IDENTITY\}\]")


class SidecarAgeTest(unittest.TestCase):
    def setUp(self) -> None:
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.tmp = Path(scratch.name)
        (self.tmp / "bin").mkdir()
        fake = self.tmp / "bin" / "litestream"
        fake.write_text(FAKE)
        fake.chmod(0o755)
        self.calls = self.tmp / "calls.txt"
        self.calls.write_text("")
        self.recipients = self.tmp / "recipients.txt"
        self.recipients.write_text("# public\nage1aaa\nage1bbb\n")
        self.identity = self.tmp / "identity.txt"
        self.identity.write_text("# created\nAGE-SECRET-KEY-AAA\n")

    def start(self, table: str = "", **env: str):
        (self.tmp / "table.txt").write_text(table)
        full = {
            **os.environ,
            "PATH": f"{self.tmp / 'bin'}:{os.environ['PATH']}",
            "FAKE_CALLS": str(self.calls), "FAKE_TABLE": str(self.tmp / "table.txt"),
            "FAKE_PROBE": "/dev/null",
            "LITESTREAM_S3_BUCKET": "b", "LITESTREAM_ACCESS_KEY_ID": "k", "LITESTREAM_SECRET_ACCESS_KEY": "s",
            **env,
        }
        return subprocess.run(["sh", str(SIDECAR), "start"], env=full, capture_output=True, text=True)

    def age(self, path: str = "slimm-age", **extra: str):
        return {"LITESTREAM_S3_PATH": path, "LITESTREAM_AGE_RECIPIENTS_FILE": str(self.recipients),
                "LITESTREAM_AGE_IDENTITY_FILE": str(self.identity), **extra}

    def test_plain_start_is_unchanged(self):
        done = self.start(LITESTREAM_S3_PATH="slimm")

        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("replicating with -config /sidecar/litestream.yml", self.calls.read_text())

    def test_age_start_uses_the_age_config_and_passes_the_keys(self):
        done = self.start(**self.age())

        self.assertEqual(done.returncode, 0, done.stderr)
        calls = self.calls.read_text()
        self.assertIn("replicating with -config /sidecar/litestream-age.yml", calls)
        self.assertIn("LITESTREAM_AGE_RECIPIENTS=age1aaa,age1bbb", calls)
        self.assertIn("LITESTREAM_AGE_IDENTITY=AGE-SECRET-KEY-AAA", calls)

    def test_age_on_a_path_without_the_suffix_is_refused(self):
        done = self.start(**self.age("slimm"))

        self.assertEqual(done.returncode, 1)
        self.assertIn("must end in -age", done.stderr)
        self.assertNotIn("replicating", self.calls.read_text())

    def test_the_age_suffix_without_age_is_refused(self):
        done = self.start(LITESTREAM_S3_PATH="slimm-age")

        self.assertEqual(done.returncode, 1)
        self.assertIn("refusing to write plain data", done.stderr)

    def test_one_age_file_without_the_other_is_refused(self):
        done = self.start(LITESTREAM_S3_PATH="slimm-age", LITESTREAM_AGE_RECIPIENTS_FILE=str(self.recipients))

        self.assertEqual(done.returncode, 1)
        self.assertIn("LITESTREAM_AGE_IDENTITY_FILE is empty", done.stderr)

    def test_an_identity_file_with_no_key_is_refused(self):
        self.identity.write_text("# nothing\n")
        done = self.start(**self.age())

        self.assertEqual(done.returncode, 1)
        self.assertIn("holds no AGE-SECRET-KEY- line", done.stderr)

    def test_a_newest_generation_the_identity_cannot_open_is_refused(self):
        done = self.start(ROW, FAKE_RESTORE_FAILS="1", **self.age())

        self.assertEqual(done.returncode, 1)
        self.assertIn("cannot be opened with the age identity", done.stderr)
        self.assertNotIn("replicating", self.calls.read_text())

    def test_an_existing_encrypted_generation_resumes_after_a_probe_restore(self):
        done = self.start(ROW, **self.age())

        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("restore -config /sidecar/litestream-age.yml -o /data/.litestream-probe.db", self.calls.read_text())
        self.assertIn("replicating", self.calls.read_text())

    def test_a_new_path_with_no_generation_needs_no_probe(self):
        self.start("", **self.age())

        self.assertNotIn("restore", self.calls.read_text())


if __name__ == "__main__":
    unittest.main()
