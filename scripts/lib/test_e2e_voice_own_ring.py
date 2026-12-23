# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import unittest

import e2e_voice_own_ring as ring


class AheadOfReport(unittest.TestCase):
    def test_a_ring_that_waits_for_the_report_is_never_ahead(self):
        self.assertEqual(ring.ahead_of_report([0.15, 0.19], [0.14, 0.19]), (0, 2))

    def test_a_ring_lit_by_the_gate_is_ahead_however_slow_the_page(self):
        self.assertEqual(ring.ahead_of_report([0.09, 0.21], [0.13, 0.17]), (1, 2))

    def test_an_onset_missing_either_time_is_not_compared(self):
        self.assertEqual(ring.ahead_of_report([None, 0.05, 0.05], [0.1, None, 0.1]), (1, 1))


class OnsetSpread(unittest.TestCase):
    def test_onsets_do_not_all_meet_the_gate_poll_at_the_same_point(self):
        loop_ms = round((ring.SILENCE_SECONDS + ring.SPEECH_SECONDS) * 1000)
        points = {n * loop_ms % 50 for n in range(ring.MIN_ONSETS)}
        self.assertEqual(len(points), ring.MIN_ONSETS)

    def test_the_run_is_long_enough_for_the_onsets_it_needs(self):
        loop = ring.SILENCE_SECONDS + ring.SPEECH_SECONDS
        self.assertGreater(ring.MEASURE_SECONDS / loop, ring.MIN_ONSETS + 1)


if __name__ == "__main__":
    unittest.main()
