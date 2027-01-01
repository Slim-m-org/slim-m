# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A sentence squeezed to catch up, or played at the wrong rate, is told as such; a lost or cut one stays lost."""
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(HERE), str(HERE / "friend")]

import numpy as np

import voices
from slimlab import media

RATE = 16000


def sentence(seed, seconds=2.5):
    """Tones of uneven length with a short rise and fall each, as unlike one another as syllables are."""
    pick = np.random.default_rng(seed)
    parts = []
    while sum(map(len, parts)) < RATE * seconds:
        t = np.arange(int(RATE * pick.uniform(0.06, 0.2))) / RATE
        tones = sum(np.sin(2 * np.pi * pick.uniform(low, high) * t) for low, high in ((150, 800), (800, 3000), (3000, 6000)))
        parts.append(0.1 * tones * np.minimum(1, np.minimum(t, t[::-1]) / 0.02))
    return np.concatenate(parts)[: int(RATE * seconds)].astype(np.float32)


def squeezed(said, long, frame=480, reach=160):
    """Shorter with the pitch kept: pieces laid over one another, each taken where it joins best."""
    step, window, out = frame // 2, np.hanning(frame), np.zeros(int(len(said) * long) + frame)
    at = 0
    for put in range(0, int(len(said) * long) - frame, step):
        near = min(max(0, int(put / long) - reach), len(said) - frame - 2 * reach)
        if put:
            follows = said[at + step : at + step + frame]
            near += int(np.argmax(np.correlate(said[near : near + frame + 2 * reach], follows, "valid")))
        at = near
        out[put : put + frame] += said[at : at + frame] * window
    return out[: int(len(said) * long)].astype(np.float32)


def judged(said, played):
    quiet = np.zeros(RATE, np.float32)
    mouth = np.concatenate([quiet, said, quiet]).astype(np.float32)
    return voices.compare((mouth, 0.0, RATE), (np.concatenate([quiet, played, quiet]).astype(np.float32), 0.0, RATE))[0]


class Rate(unittest.TestCase):
    said = sentence(1)

    def verdicts(self, heard):
        return media.verdict(heard, None), media.verdict(heard, None, broke=True)

    def test_the_same_is_clear(self):
        heard = judged(self.said, self.said)
        self.assertNotIn("faster_pct", heard)
        self.assertEqual(self.verdicts(heard), ("clear", "clear"))

    def test_squeezed_is_caught_up_and_a_fault_only_in_a_fresh_call(self):
        heard = judged(self.said, squeezed(self.said, 0.92))
        self.assertIn(heard.get("faster_pct"), range(7, 11), heard)
        self.assertEqual(self.verdicts(heard), ("fast", "clear"))

    def test_44100_taken_for_48000_is_always_a_fault(self):
        long = 44100 / 48000
        heard = judged(self.said, np.interp(np.arange(0, len(self.said), 1 / long), np.arange(len(self.said)), self.said))
        self.assertAlmostEqual(heard.get("wrong_rate", 0), long, 2, heard)
        self.assertEqual(self.verdicts(heard), ("wrong rate", "wrong rate"))

    def test_half_a_sentence_and_silence_are_lost(self):
        for played in (self.said[: len(self.said) // 2], np.zeros(len(self.said)), sentence(2)):
            heard = judged(self.said, played)
            self.assertNotIn("faster_pct", heard)
            self.assertNotIn("wrong_rate", heard)
            self.assertIn("lost", self.verdicts(heard))

    def test_a_delay_that_stays_is_told(self):
        late = lambda *delays: [{"heard": True, "delay_ms": ms} for ms in delays]
        self.assertEqual(media.delay_after_break(late(1900, 400)), (True, ""))
        self.assertFalse(media.delay_after_break(late(1900, 900))[0])
        self.assertIn("too few", media.delay_after_break(late(1900))[1])

    def test_after_a_cut_only_what_was_said_once_settled_is_judged(self):
        said = lambda *pairs: [{"heard": True, "t": 1000 + at, "delay_ms": ms} for at, ms in pairs]
        late = media.SETTLE_S
        self.assertEqual(media.delay_after_break(said((5, 1900), (late, 400)), back=1000), (True, ""))
        # A late last sentence does not excuse one before it that was late after the time was up.
        down, words = media.delay_after_break(said((late + 1, 900), (late + 7, 400)), back=1000)
        self.assertFalse(down)
        self.assertIn("900 ms", words)
        down, words = media.delay_after_break(said((5, 1900), (late - 1, 1900)), back=1000)
        self.assertTrue(down)
        self.assertIn("not judged", words)

    def test_what_the_buffer_held_is_read_from_two_readings(self):
        reading = lambda ssrc, delay, count: {"peer": 0, "ssrc": ssrc, "jitterBufferDelay": delay, "jitterBufferEmittedCount": count}
        self.assertEqual(media.held([reading(1, 10.0, 1000)], [reading(1, 50.0, 2000)]), 40)
        self.assertEqual(media.held([reading(1, 10.0, 1000)], [reading(2, 4.0, 100)]), 40)
        self.assertIsNone(media.held(None, []))


if __name__ == "__main__":
    unittest.main()
