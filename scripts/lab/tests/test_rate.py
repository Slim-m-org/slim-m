# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A sentence played at the wrong rate is told as such, and not as one that never came."""
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(HERE), str(HERE / "friend")]

import numpy as np

import voices

RATE = 16000


def sentence(seed, seconds=2.5):
    """Tones that change every 80 ms, as unlike one another as syllables are."""
    pick = np.random.default_rng(seed)
    t = np.arange(int(RATE * 0.08)) / RATE
    return np.concatenate([0.3 * np.sin(2 * np.pi * pick.uniform(200, 3000) * t) for _ in range(int(seconds / 0.08))]).astype(np.float32)


def heard_as(said, long):
    played = np.interp(np.arange(0, len(said), 1 / long), np.arange(len(said)), said)
    return voices.spectrum(np.concatenate([np.zeros(RATE), played, np.zeros(RATE)]).astype(np.float32))


class Rate(unittest.TestCase):
    def test_44100_taken_for_48000_is_named(self):
        said = sentence(1)
        self.assertEqual(voices.off_rate(said, heard_as(said, 44100 / 48000)), 0.919)

    def test_another_sentence_is_not_taken_for_it(self):
        self.assertIsNone(voices.off_rate(sentence(1), heard_as(sentence(2), 44100 / 48000)))


if __name__ == "__main__":
    unittest.main()
