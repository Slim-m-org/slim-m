# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A path filter must still name a file once it has become a folder, and the server's test inputs.

`http/voice*.rs` matched nothing after `voice.rs` became `http/voice/`, so a PR that touched only
the folder skipped the e2e run. server-ci likewise has to see every file outside `crates/` that a
server test reads.
"""
import re
import subprocess
import unittest
from pathlib import Path

from test_ci_triggers_cover_their_inputs import WORKFLOWS, ROOT, code_only, covers, event_paths, globs

HTTP = "crates/slimm-server/src/http/"
E2E = ("e2e.yml", "e2e-playwright.yml")


def pull_request_paths(name: str) -> list[str]:
    text = code_only((WORKFLOWS / name).read_text())
    block = re.search(r"^  pull_request:\n((?:    .*\n|\s*\n)+)", text, re.M)
    paths = globs(block.group(1)) if block else []
    assert paths, f"{name} has no pull_request paths"
    return paths


def tracked(pattern: str) -> list[str]:
    return subprocess.run(["git", "ls-files", pattern], cwd=ROOT, capture_output=True, text=True,
                          check=True).stdout.split()


def outside_inputs() -> set[str]:
    found = set()
    for path in tracked("crates/slimm-server/*.rs"):
        text = code_only((ROOT / path).read_text(errors="ignore"))
        for match in re.finditer(r"(?:\.\./)+((?:docs|schema|client)/[A-Za-z0-9_./-]*)", text):
            found.add(match.group(1))
    return found


class WorkflowPathsCoverSplitSources(unittest.TestCase):
    def test_a_file_pattern_with_a_folder_beside_it_also_names_the_folder(self):
        for name in E2E:
            paths = pull_request_paths(name)
            for pattern in paths:
                found = re.fullmatch(rf"{HTTP}([a-z_]+)\*?\.rs", pattern)
                if found and (ROOT / HTTP / found.group(1)).is_dir():
                    self.assertIn(f"{HTTP}{found.group(1)}/**", paths, f"{name} misses the {found.group(1)} folder")

    def test_the_e2e_filters_name_the_voice_and_canvas_feature_folders(self):
        for name in E2E:
            paths = pull_request_paths(name)
            for feature in ("voice", "canvas"):
                self.assertIn(f"client/packages/app/lib/src/features/{feature}/**", paths, name)

    def test_server_ci_sees_every_file_outside_crates_that_a_server_test_reads(self):
        inputs = {p for p in outside_inputs() if p != "schema/openapi.yaml"}
        self.assertTrue(inputs)
        text = code_only((WORKFLOWS / "server-ci.yml").read_text())
        for event in ("push", "pull_request"):
            paths = event_paths(text, event)
            for needed in sorted(inputs):
                self.assertTrue(covers(paths, needed), f"server-ci {event} paths miss {needed}")

    def test_the_supervisor_and_client_filters_see_what_their_tests_build_on(self):
        for event in ("push", "pull_request"):
            sup = event_paths(code_only((WORKFLOWS / "supervisor-ci.yml").read_text()), event)
            for needed in ("Cargo.lock", "Cargo.toml", "rust-toolchain.toml"):
                self.assertIn(needed, sup, f"supervisor-ci {event}")
            client = event_paths(code_only((WORKFLOWS / "client-ci.yml").read_text()), event)
            self.assertTrue(covers(client, "schema/test-vectors/canvas_edge_hull.json"), f"client-ci {event}")


if __name__ == "__main__":
    unittest.main()
