# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What the app handed to the loudspeaker stands in for a recording only where that is empty."""
import sys
import tempfile
import unittest
from pathlib import Path

LAB = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(LAB), str(LAB / "friend")]

from played import Played  # noqa: E402
from slimlab import media  # noqa: E402

LINE = b"(audio_device_buffer.cc:506): [PLAY: 10000msec, 48kHz] callbacks: 1000, samples: 480000, rate: 47995, rate diff: 0%%, level: %d\n"


def said(level_db=-90.0, verdict="lost"):
    return {"t": 100.0, "long": 3.0, "verdict": verdict, "level_db": level_db}


class HandedTest(unittest.TestCase):
    def test_a_stretch_of_the_log_has_its_time_and_level(self):
        with tempfile.TemporaryDirectory() as folder:
            log = Path(folder) / "app.err"
            log.write_bytes(LINE % 7)
            played = Played(log)
            with log.open("ab") as more:
                more.write(LINE % 13346)
            played.read(now=200.0)
            self.assertIn((190.0, 200.0, 13346), played.spans)
            self.assertEqual([13346], [span[2] for span in played.spans])

    def test_only_an_empty_recording_with_loud_sound_handed_out_then_counts(self):
        loud, quiet, late = (95.0, 105.0, 13346), (95.0, 105.0, 1), (200.0, 210.0, 13346)
        for sentence, handed, verdict in [(said(), [loud], "unrecorded"), (said(), [quiet], "lost"), (said(), [late], "lost"), (said(-12.0), [loud], "lost")]:
            media.unrecorded([sentence], handed)
            self.assertEqual(verdict, sentence["verdict"], (sentence, handed))


if __name__ == "__main__":
    unittest.main()
