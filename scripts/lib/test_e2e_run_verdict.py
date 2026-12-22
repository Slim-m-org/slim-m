# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A run that exercised nothing must not read as a pass."""
import contextlib
import io
import unittest
from unittest import mock

import e2e_parallel as par
import e2e_run
from e2e_abort import BrowserDead
from e2e_skip import Skip


def _ok():
    pass


def _skip():
    raise Skip


def _boom():
    raise RuntimeError("broken")


def _run(scenarios, only=(), exact=None):
    with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
        return e2e_run.run_selected(scenarios, list(only), exact, lambda: None)


class Verdict(unittest.TestCase):
    def test_a_filter_that_matches_nothing_fails(self):
        results = _run([("chat send", _ok)], only=["typo"])
        self.assertEqual(results, [])
        self.assertEqual(e2e_run.verdict(results)[0], 1)

    def test_an_exact_list_that_matches_nothing_fails(self):
        results = _run([("chat send", _ok)], exact={"renamed"})
        self.assertEqual(e2e_run.verdict(results)[0], 1)

    def test_a_skipped_scenario_is_not_counted_as_passed(self):
        results = _run([("a", _ok), ("b opt in", _skip)])
        self.assertEqual([r["ok"] for r in results], [True, None])
        self.assertEqual(e2e_run.verdict(results)[0], 0)

    def test_a_pass_names_what_it_skipped(self):
        code, message = e2e_run.verdict(_run([("a", _ok), ("b opt in", _skip)]))
        self.assertEqual(code, 0)
        self.assertIn("1 skipped", message)
        self.assertIn("  - b opt in", message)
        self.assertNotIn("every scenario,", message)

    def test_a_run_of_only_skips_fails(self):
        self.assertEqual(e2e_run.verdict(_run([("b opt in", _skip)]))[0], 1)

    def test_a_failure_still_fails_and_is_named(self):
        code, message = e2e_run.verdict(_run([("a", _ok), ("b", _boom)]))
        self.assertEqual(code, 1)
        self.assertIn("  - b", message)


def _dead():
    raise BrowserDead("alice's browser stopped answering")


class DeadBrowser(unittest.TestCase):
    def test_the_run_stops_at_the_scenario_whose_browser_died(self):
        ran = []
        results = _run([("a", _ok), ("b", _dead), ("c", lambda: ran.append("c"))])
        self.assertEqual([r["name"] for r in results], ["a", "b"])
        self.assertEqual(ran, [])
        self.assertEqual(e2e_run.verdict(results)[0], 1)

    def test_a_death_hidden_behind_another_error_still_stops_the_run(self):
        def wrapped():
            try:
                _dead()
            except BrowserDead as err:
                raise AssertionError("the label never appeared") from err

        results = _run([("b", wrapped), ("c", _ok)])
        self.assertEqual([r["name"] for r in results], ["b"])

    def test_an_ordinary_failure_does_not_stop_the_run(self):
        results = _run([("b", _boom), ("c", _ok)])
        self.assertEqual([r["ok"] for r in results], [False, True])


class ParallelRun(unittest.TestCase):
    def test_an_empty_plan_returns_two_before_dealing(self):
        with mock.patch.object(par.e2e_run, "scenario_names", return_value=["chat send"]), \
                mock.patch.dict(par.os.environ, {"E2E_ONLY": "typo"}), \
                contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(par.main(["--plan"]), 2)

    def test_merge_drops_skipped_rows(self):
        env = {"E2E_RESULTS": "x"}
        rows = [{"name": "a", "ok": True, "seconds": 1.0},
                {"name": "b", "ok": None, "skipped": True, "seconds": 0.0}]
        with mock.patch.object(par, "read_results", return_value=rows):
            merged = par.merge([(env, ["a", "b"])], ["a", "b"])
        self.assertEqual([r[0] for r in merged], ["a"])

    def test_a_shard_that_only_skipped_does_not_fail_the_run(self):
        envs = [({"E2E_RESULTS": "a"}, ["a"]), ({"E2E_RESULTS": "b"}, ["b opt in"])]
        by_path = {"a": [{"name": "a", "ok": True, "seconds": 1.0}],
                   "b": [{"name": "b opt in", "ok": None, "skipped": True, "seconds": 0.0}]}
        with mock.patch.object(par, "read_results", side_effect=lambda e: by_path[e["E2E_RESULTS"]]):
            rows = par.merge(envs, ["a", "b opt in"])
            codes = par.forgive_all_skipped(envs, [0, 1], rows)
        self.assertEqual(codes, [0, 0])

    def test_a_run_where_every_shard_skipped_still_fails(self):
        envs = [({"E2E_RESULTS": "b"}, ["b opt in"])]
        rows_json = [{"name": "b opt in", "ok": None, "skipped": True, "seconds": 0.0}]
        with mock.patch.object(par, "read_results", return_value=rows_json):
            rows = par.merge(envs, ["b opt in"])
            self.assertEqual(par.forgive_all_skipped(envs, [1], rows), [1])

    def test_a_shard_that_failed_a_scenario_keeps_its_code(self):
        envs = [({"E2E_RESULTS": "a"}, ["a", "b"])]
        rows_json = [{"name": "a", "ok": False, "seconds": 1.0},
                     {"name": "b", "ok": None, "skipped": True, "seconds": 0.0}]
        with mock.patch.object(par, "read_results", return_value=rows_json):
            rows = par.merge(envs, ["a", "b"])
            self.assertEqual(par.forgive_all_skipped(envs, [1], rows), [1])


if __name__ == "__main__":
    unittest.main()
