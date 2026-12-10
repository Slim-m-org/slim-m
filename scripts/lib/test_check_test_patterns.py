# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Unit coverage for scripts/check-test-patterns.py, the find.byType and pumpAndSettle ratchet."""
import importlib.util
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("check_test_patterns", SCRIPTS / "check-test-patterns.py")
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)


class CountingTest(unittest.TestCase):
    def test_counts_each_pattern(self):
        source = "find.byType(A); find.byType(B); await tester.pumpAndSettle();"
        self.assertEqual(gate.counts_in(source), (2, 1))

    def test_comments_do_not_count(self):
        source = "// find.byType(A) and pumpAndSettle\n/* pumpAndSettle */\nfind.byType(B);"
        self.assertEqual(gate.counts_in(source), (1, 0))

    def test_a_test_title_naming_a_pattern_does_not_count(self):
        source = "testWidgets('pumpAndSettle hangs on find.byType', (t) async { await t.pump(); });"
        self.assertEqual(gate.counts_in(source), (0, 0))

    def test_a_pattern_inside_an_interpolation_still_counts(self):
        self.assertEqual(gate.counts_in("final s = '${find.byType(A)}';"), (1, 0))

    def test_similar_names_do_not_count(self):
        self.assertEqual(gate.counts_in("find.byKey(k); tester.pump(); pumpAndSettleLater();"), (0, 0))


class TypeOnlyPredicateTest(unittest.TestCase):
    def byType(self, source):
        return gate.counts_in(source)[0]

    def test_type_only_forms_count_as_find_by_type(self):
        for source in (
            "find.byWidgetPredicate((w) => w is X)",
            "find.byWidgetPredicate((widget) => widget is X<Y>)",
            "find.byWidgetPredicate((w) { return w is X; })",
            "find.byWidgetPredicate((Widget w) => w is X, description: 'x')",
        ):
            self.assertEqual(self.byType(source), 1, source)

    def test_a_property_check_is_not_counted(self):
        for source in (
            "find.byWidgetPredicate((w) => w is X && w.foo == 1)",
            "find.byWidgetPredicate((w) => w is X ? true : false)",
            "find.byWidgetPredicate((w) => w is! X)",
        ):
            self.assertEqual(self.byType(source), 0, source)

    def test_a_commented_out_predicate_is_not_counted(self):
        self.assertEqual(self.byType("// find.byWidgetPredicate((w) => w is X)\n/* find.byWidgetPredicate((w) => w is X) */"), 0)

    def test_a_predicate_inside_a_string_is_not_counted(self):
        self.assertEqual(self.byType("final s = 'find.byWidgetPredicate((w) => w is X)';"), 0)

    def test_a_multi_line_predicate_counts(self):
        self.assertEqual(self.byType("find.byWidgetPredicate(\n  (w) =>\n      w is X,\n)"), 1)

    def test_it_adds_to_a_plain_find_by_type(self):
        self.assertEqual(self.byType("find.byType(A); find.byWidgetPredicate((w) => w is B);"), 2)


class CeilingTest(unittest.TestCase):
    def test_a_new_file_has_a_ceiling_of_zero(self):
        self.assertEqual(len(gate.over_ceiling({"a.dart": (1, 0)}, {})), 1)

    def test_a_file_may_keep_what_it_has_but_not_gain(self):
        allowed = {"a.dart": (2, 3)}
        self.assertEqual(gate.over_ceiling({"a.dart": (2, 3)}, allowed), [])
        self.assertEqual(gate.over_ceiling({"a.dart": (1, 0)}, allowed), [])
        self.assertEqual(len(gate.over_ceiling({"a.dart": (3, 3)}, allowed)), 1)
        self.assertEqual(len(gate.over_ceiling({"a.dart": (2, 4)}, allowed)), 1)

    def test_one_file_gaining_is_not_offset_by_another_losing(self):
        allowed = {"a.dart": (2, 0), "b.dart": (5, 0)}
        problems = gate.over_ceiling({"a.dart": (3, 0), "b.dart": (1, 0)}, allowed)
        self.assertEqual(problems, ["a.dart: 3 find.byType, ceiling 2"])

    def test_update_only_lowers_and_drops_empty_files(self):
        allowed = {"a.dart": (4, 4), "b.dart": (1, 0), "c.dart": (2, 2)}
        counts = {"a.dart": (1, 9), "b.dart": (0, 0), "c.dart": (2, 2), "new.dart": (3, 3)}
        self.assertEqual(gate.lowered(counts, allowed), {"a.dart": (1, 4), "c.dart": (2, 2)})


class EndToEndTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.repo = Path(tmp.name)
        subprocess.run(["git", "init", "-q"], cwd=self.repo, check=True)
        (self.repo / "scripts" / "lib").mkdir(parents=True)
        for rel in ("check-test-patterns.py", "lib/dart_source.py"):
            shutil.copy(SCRIPTS / rel, self.repo / "scripts" / rel)
        (self.repo / "scripts" / "test-pattern-allow.txt").write_text("")
        self.tests = self.repo / "client" / "packages" / "app" / "test"
        self.tests.mkdir(parents=True)

    def _run(self, *args):
        subprocess.run(["git", "add", "-A"], cwd=self.repo, check=True)
        return subprocess.run(
            [sys.executable, "scripts/check-test-patterns.py", *args],
            cwd=self.repo, capture_output=True, text=True)

    def test_a_clean_tree_passes_and_an_added_finder_fails(self):
        (self.tests / "a_test.dart").write_text("void main() { find.text('x'); }\n")
        self.assertEqual(self._run().returncode, 0)
        (self.tests / "a_test.dart").write_text("void main() { find.byType(A); }\n")
        result = self._run()
        self.assertEqual(result.returncode, 1)
        self.assertIn("a_test.dart", result.stdout)

    def test_update_never_raises_a_ceiling(self):
        (self.tests / "a_test.dart").write_text("void main() { await t.pumpAndSettle(); }\n")
        self.assertEqual(self._run().returncode, 1)
        self.assertEqual(self._run("--update").returncode, 1)
        allow = (self.repo / "scripts" / "test-pattern-allow.txt").read_text()
        self.assertNotIn("a_test.dart", allow)


if __name__ == "__main__":
    unittest.main()
