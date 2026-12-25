# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The desktop delay scenario's own arithmetic, on made-up recordings."""
import os
import struct
import tempfile
import unittest

import e2e_voice_desktop_latency as scenario

try:
    import numpy as np
    import desktop_latency_dsp as dsp
except ImportError:
    np = None


def _speech(seconds, seed=1):
    """Noise bursts at a syllable rate, which match only themselves."""
    noise = np.random.default_rng(seed).normal(0, 0.1, seconds * dsp.RATE)
    t = np.arange(len(noise)) / dsp.RATE
    return (noise * (0.55 + 0.45 * np.sin(2 * np.pi * 3 * t))).astype("<f4")


def _late(samples, ms):
    gap = np.zeros(ms * dsp.RATE // 1000, "<f4")
    return np.concatenate([gap, samples])[:len(samples)]


@unittest.skipIf(np is None, "numpy is not installed")
class Delay(unittest.TestCase):
    def test_a_known_delay_is_read_to_the_millisecond(self):
        mic = _speech(16)
        row = dsp.analyze(mic, 0.3 * _late(mic, 137))
        self.assertGreater(row["n"], 10)
        self.assertAlmostEqual(row["median_ms"], 137, delta=1)
        self.assertEqual(row["dropped_pct"], 0)

    def test_missing_frames_are_counted(self):
        mic = _speech(16)
        spk = _late(mic, 100)
        for start in range(0, len(spk), dsp.RATE // 2):
            spk[start:start + 2 * dsp.FRAME] = 0
        row = dsp.analyze(mic, spk)
        self.assertAlmostEqual(row["median_ms"], 100, delta=1)
        self.assertGreater(row["dropped_pct"], 3)

    def test_silence_and_a_stranger_match_nothing(self):
        mic = _speech(16)
        self.assertEqual(dsp.analyze(mic, np.zeros_like(mic)), {"n": 0})
        self.assertEqual(dsp.analyze(mic, _speech(16, seed=2)), {"n": 0})
        self.assertEqual(dsp.analyze(mic[:100], mic[:100]), {"n": 0})

    def test_a_probe_file_is_read_with_its_gaps_and_a_torn_end(self):
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "x.probe")
            with open(path, "wb") as fh:
                for position, value in ((0, 1.0), (2, 2.0), (6, 3.0)):
                    fh.write(struct.pack("<qi4f", position, 2, value, value, -value, -value))
                fh.write(struct.pack("<qif", 8, 2, 9.0))
            mic, spk, missed = dsp.read_probe(path)
        self.assertEqual(mic.tolist(), [1, 1, 2, 2, 3, 3])
        self.assertEqual(spk.tolist(), [-1, -1, -2, -2, -3, -3])
        self.assertEqual(missed, 1)


def _row(arm, median, dropped=0.0, profile="clean"):
    return {"arm": arm, "profile": profile, "median_ms": median, "dropped_pct": dropped}


class Verdict(unittest.TestCase):
    def test_arms_take_turns_and_each_round_turns_around(self):
        self.assertEqual(scenario.rounds({"a": 0, "b": 0}, 2),
                         [(0, "a"), (0, "b"), (1, "b"), (1, "a")])

    def test_the_spread_is_over_launches(self):
        table = scenario.summarize([_row("standard", v) for v in (180, 150, 210)])
        self.assertEqual(table[("standard", "clean")],
                         {"runs": 3, "median_ms": 180, "lowest_ms": 150, "highest_ms": 210, "dropped_pct": 0})

    def test_lost_speech_fails(self):
        def verdict(dropped):
            return scenario.problems(scenario.summarize(
                [_row("standard", 180), _row("low-delay", 200, dropped)]))
        self.assertEqual(verdict(0.0), [])
        self.assertEqual(len(verdict(9)), 1)
        self.assertEqual(scenario.problems({}), [])

    def test_a_switch_must_change_the_delay_and_keep_the_voice(self):
        def verdict(on_values, dropped=0.0):
            return scenario.switch_problems(
                [{"off": _row("", 180), "on": _row("", v, dropped)} for v in on_values])
        self.assertEqual(verdict([150, 150, 230]), [])
        self.assertEqual(len(verdict([175, 179, 150])), 1)
        self.assertEqual(len(verdict([150, 150, 150], dropped=40.0)), 1)


if __name__ == "__main__":
    unittest.main()
