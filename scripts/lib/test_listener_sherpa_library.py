# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""CI links the listener against the pinned sherpa-onnx library, unpacked where the Rust cache does not empty it."""

import re
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]


class ListenerSherpaLibrary(unittest.TestCase):
    def test_ci_links_the_library_from_outside_the_target_folder(self):
        action = (REPO / ".github/actions/listener-build-deps/action.yml").read_text()
        exported = re.findall(r'^\s*echo "SHERPA_ONNX_(\w+)=(.*)"$', action, re.M)
        self.assertEqual(exported, [("LIB_DIR", "$RUNNER_TEMP/sherpa/lib")])

    def test_a_build_restored_from_the_cache_finds_the_library_when_it_runs(self):
        action = (REPO / ".github/actions/listener-build-deps/action.yml").read_text()
        paths = re.findall(r'^\s*echo "LD_LIBRARY_PATH=([^:$"]*\$?[^:$"]*)', action, re.M)
        self.assertEqual(paths, ["$RUNNER_TEMP/sherpa/lib"])

    def test_the_library_is_the_version_the_crate_was_written_for(self):
        script = (REPO / "docker/listener-sherpa.sh").read_text()
        manifest = (REPO / "crates/slimm-listener/Cargo.toml").read_text()
        library = re.search(r"^version=([\d.]+)$", script, re.M)
        crate = re.search(r'^sherpa-onnx = \{ version = "=([\d.]+)"', manifest, re.M)
        self.assertEqual(library.group(1), crate.group(1))


if __name__ == "__main__":
    unittest.main()
