# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Every image push goes through .github/actions/push-image, which tries a refused push once more."""
import re
import unittest
from pathlib import Path

GH = Path(__file__).resolve().parents[2] / ".github"
SHARED = GH / "actions" / "push-image" / "action.yml"
STEP = re.compile(r"^(\s*)-\s")
DIRECT = re.compile(r"uses:\s*docker/build-push-action@")


def steps_using(text: str) -> list[str]:
    """Each step that runs docker/build-push-action, comments removed."""
    lines = [line for line in text.splitlines() if line.strip() and not line.lstrip().startswith("#")]
    found = []
    for i, line in enumerate(lines):
        if not DIRECT.search(line):
            continue
        start = next(j for j in range(i, -1, -1) if STEP.match(lines[j]))
        indent = len(STEP.match(lines[start]).group(1))
        end = next((j for j in range(start + 1, len(lines)) if len(lines[j]) - len(lines[j].lstrip()) <= indent), len(lines))
        found.append("\n".join(lines[start:end]))
    return found


def pushes(step: str) -> bool:
    """A direct step must say outright that it pushes nothing."""
    quiet = re.search(r"^\s+(push:\s*false|outputs:\s*type=cacheonly)\s*$", step, re.M)
    return not quiet or re.search(r"push=|--push|type=registry", step) is not None


class ImagePushesTryTwice(unittest.TestCase):
    def test_no_workflow_or_action_pushes_past_the_shared_action(self):
        files = [*GH.glob("workflows/*.yml"), *GH.glob("actions/*/action.yml")]
        offenders = [str(path.relative_to(GH)) for path in sorted(files) if path != SHARED
                     for step in steps_using(path.read_text()) if pushes(step)]
        self.assertEqual(offenders, [], "push through ./.github/actions/push-image")

    def test_the_shared_action_tries_twice_and_the_second_failure_stands(self):
        first, again = steps_using(SHARED.read_text())
        self.assertIn("continue-on-error: true", first)
        self.assertIn("if: steps.first.outcome == 'failure'", again)
        self.assertNotIn("continue-on-error", again)

    def test_both_tries_get_the_same_inputs(self):
        first, again = (step.split("with:")[1] for step in steps_using(SHARED.read_text()))
        self.assertEqual(first, again)
        declared = re.findall(r"^  ([a-z-]+):$", SHARED.read_text().split("outputs:\n  digest:")[0], re.M)
        self.assertEqual(re.findall(r"^\s+([a-z-]+): \$\{\{ inputs\.\1 \}\}$", first, re.M), declared)

    def test_a_pushing_step_is_seen(self):
        for body in ("push: true", "tags: x", "outputs: type=image,name=x,push=true",
                     "push: false\n          outputs: type=registry"):
            text = f"    steps:\n      - uses: docker/build-push-action@abc\n        with:\n          {body}\n"
            self.assertTrue(pushes(steps_using(text)[0]), body)

    def test_a_step_that_only_builds_is_accepted(self):
        text = "    steps:\n      - uses: docker/build-push-action@abc\n        with:\n          push: false\n      - run: x\n"
        self.assertFalse(pushes(steps_using(text)[0]))


if __name__ == "__main__":
    unittest.main()
