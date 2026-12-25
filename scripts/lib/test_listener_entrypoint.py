# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The listener image's start script when the speech model is missing, damaged or cannot be fetched.

Runs the real script with stand-ins for curl, sha256sum, sleep and the listener. A file's content stands for its checksum."""

import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

ENTRYPOINT = Path(__file__).resolve().parents[2] / "docker" / "listener-entrypoint.sh"
PINNED = re.compile(r"([\w.]+\.(?:onnx|txt))\"? (?:\"[^\"]*\" )?([0-9a-f]{64})")

CURL = """#!/bin/sh
for last; do :; done
while [ "$1" != -o ]; do shift; done
echo "$last" >> "$STATE/fetched"
case "$last" in *$DOWN*) printf half > "$2"; exit 23 ;; esac
cp "$STATE/sums/$(basename "$last")" "$2"
"""
SHA256SUM = """#!/bin/sh
echo "$(cat "$1")  $1"
"""
SLEEP = """#!/bin/sh
echo "$1" >> "$STATE/slept"
exit 9
"""
LISTENER = """#!/bin/sh
echo "started $LISTENER_ENGINE"
"""


class ListenerEntrypoint(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        for name in ("bin", "models", "licences", "sums"):
            (self.root / name).mkdir()
        for name, text in (("curl", CURL), ("sha256sum", SHA256SUM), ("sleep", SLEEP), ("listener", LISTENER)):
            (self.root / "bin" / name).write_text(text)
            (self.root / "bin" / name).chmod(0o755)
        for name in ("NVIDIA-Open-Model-License.txt", "Notice.txt"):
            (self.root / "licences" / name).write_text(name)
        script = ENTRYPOINT.read_text()
        self.pinned = dict(PINNED.findall(script))
        self.assertEqual(len(self.pinned), 4, "the script pins Parakeet's four files")
        for name, checksum in {**self.pinned, "ggml-base.bin": "whisper-sum"}.items():
            (self.root / "sums" / name).write_text(checksum)
        script = script.replace("/usr/local/bin/slimm-listener", str(self.root / "bin" / "listener"))
        script = script.replace("/usr/share/licenses/slimm-listener", str(self.root / "licences"))
        self.script = self.root / "entrypoint.sh"
        self.script.write_text(script)
        self.folder = self.root / "models" / "parakeet"

    def start(self, down="nothing-is-down", **env):
        env = {
            "PATH": f"{self.root / 'bin'}:{os.environ['PATH']}",
            "STATE": str(self.root),
            "DOWN": down,
            "PARAKEET_MODEL": str(self.folder),
            "PARAKEET_MODEL_URL": "https://models.test/parakeet",
            "WHISPER_MODEL": str(self.root / "models" / "ggml-base.bin"),
            "WHISPER_MODEL_URL": "https://models.test/ggml-base.bin",
            "WHISPER_MODEL_SHA256": "whisper-sum",
            "WHISPER_LANGUAGE": "en",
            **env,
        }
        return subprocess.run(["sh", str(self.script)], env=env, capture_output=True, text=True, timeout=30)

    def test_english_starts_parakeet_with_the_licence_beside_the_model(self):
        self.assertIn("started parakeet", self.start().stdout)
        found = {path.name for path in self.folder.iterdir()}
        self.assertEqual(found, {*self.pinned, "NVIDIA-Open-Model-License.txt", "Notice.txt"})

    def test_another_language_and_the_way_back_start_whisper(self):
        for env in ({"WHISPER_LANGUAGE": "de"}, {"WHISPER_LANGUAGE": ""}, {"LISTENER_ENGINE": "whisper"}):
            self.assertIn("started whisper", self.start(**env).stdout)
        self.assertFalse(self.folder.exists())

    def test_a_failed_download_falls_back_to_whisper_and_says_so(self):
        for engine in ("auto", "parakeet"):
            done = self.start(down="encoder", LISTENER_ENGINE=engine)
            self.assertIn("started whisper", done.stdout)
            self.assertIn("whisper writes the captions", done.stderr)
            self.assertEqual(list(self.folder.iterdir()), [], "a half file must not fill the disk")

    def test_a_damaged_file_is_fetched_again(self):
        self.start()
        (self.folder / "encoder.int8.onnx").write_text("cut short")
        self.assertIn("started parakeet", self.start().stdout)
        self.assertEqual((self.folder / "encoder.int8.onnx").read_text(), self.pinned["encoder.int8.onnx"])

    def test_a_folder_that_takes_no_licence_still_starts(self):
        self.start()
        (self.root / "licences" / "Notice.txt").unlink()
        self.assertIn("started parakeet", self.start().stdout)

    def test_without_any_model_it_waits_instead_of_ending_at_once(self):
        done = self.start(down="models.test")
        self.assertNotIn("started", done.stdout)
        self.assertEqual((self.root / "slept").read_text(), "300\n")


if __name__ == "__main__":
    unittest.main()
