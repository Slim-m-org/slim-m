# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import unittest

import e2e_camera_quality as cq


def out(ssrc, rid, height, frames):
    return {"ssrc": ssrc, "rid": rid, "frameWidth": height * 16 // 9, "frameHeight": height,
            "framesEncoded": frames}


def inbound(ssrc, decoded, freezes=0):
    return {"ssrc": ssrc, "framesDecoded": decoded, "freezeCount": freezes}


def window(heights, fps=30, seconds=10, viewer=None, freezes=0, limit=None):
    """Samples one second apart from layers that each encode `fps` frames a second."""
    rows = []
    for t in range(seconds + 1):
        layers = [out(i + 1, "qhf"[i], h, t * fps) for i, h in enumerate(heights)]
        if limit:
            for layer in layers:
                layer["qualityLimitationReason"] = limit
        rows.append({"t": float(t), "out": layers,
                     "in": [inbound(9, int(t * (viewer if viewer is not None else fps)), freezes * t)]})
    return rows


class LayersTest(unittest.TestCase):
    def test_every_encoding_layer_is_counted_smallest_first(self):
        self.assertEqual([h for _, _, h in cq.live_layers(window([360, 180, 720]))], [180, 360, 720])

    def test_a_layer_that_stopped_encoding_is_not_live(self):
        samples = window([180, 360, 720])
        for s in samples:
            s["out"].append(out(7, "f", 1080, 500))
        self.assertEqual([h for _, _, h in cq.live_layers(samples)], [180, 360, 720])


class RatesTest(unittest.TestCase):
    def test_the_top_layer_rate_is_frames_over_the_window(self):
        self.assertEqual(cq.top_layer_fps(window([180, 720], fps=30)), 30.0)

    def test_viewer_rate_and_freezes_are_deltas(self):
        samples = window([180, 360], viewer=24, freezes=1)
        self.assertEqual(cq.viewer_fps(samples), 24.0)
        self.assertEqual(cq.viewer_freezes(samples), 10)


class ProblemsTest(unittest.TestCase):
    def test_a_healthy_720p_camera_has_none(self):
        self.assertEqual(cq.problems("720p", window([180, 360, 720])), [])

    def test_a_healthy_360p_camera_has_two_layers(self):
        self.assertEqual(cq.problems("360p", window([180, 360], fps=30)), [])

    def test_360p_is_held_to_the_same_frame_rate_floor_as_the_rest(self):
        self.assertTrue(any("encoded" in p for p in cq.problems("360p", window([180, 360], fps=20))))

    def test_a_quality_that_never_applied_keeps_the_old_layers(self):
        found = cq.problems("360p", window([180, 360, 720]))
        self.assertEqual(len(found), 1)
        self.assertIn("layers [180, 360, 720], expected [180, 360]", found[0])

    def test_a_slow_sender_or_viewer_is_named(self):
        self.assertTrue(any("encoded" in p for p in cq.problems("720p", window([180, 360, 720], fps=15))))
        self.assertTrue(any("decoded" in p for p in cq.problems("720p", window([180, 360, 720], viewer=15))))

    def test_a_busy_ci_machine_is_not_a_slow_720p_camera(self):
        self.assertEqual(cq.problems("720p", window([180, 360, 720], fps=25, viewer=23)), [])

    def test_a_ramping_top_layer_is_not_yet_at_full_rate(self):
        self.assertFalse(cq.at_full_rate(window([180, 360, 720], fps=9.5, viewer=11)))
        self.assertFalse(cq.at_full_rate(window([180, 360, 720], fps=29, viewer=22)))
        self.assertTrue(cq.at_full_rate(window([180, 360, 720], fps=29, viewer=28)))

    def test_a_freeze_fails(self):
        self.assertTrue(any("froze" in p for p in cq.problems("720p", window([180, 360, 720], freezes=1))))


class LastingProblemsTest(unittest.TestCase):
    def measured(self, *windows):
        """Runs the check over the given windows; returns (row, problems, windows used)."""
        left = list(enumerate(windows))
        row, found = cq.lasting_problems("1080p", lambda: left.pop(0))
        return row, found, len(windows) - len(left)

    def test_a_clean_window_is_measured_once(self):
        good = window([180, 360, 1080])
        self.assertEqual(self.measured(good, good), (0, [], 1))

    def test_one_freeze_that_does_not_come_back_passes(self):
        self.assertEqual(self.measured(window([180, 360, 1080], freezes=1), window([180, 360, 1080])), (1, [], 2))

    def test_a_problem_in_both_windows_fails(self):
        slow = window([180, 360, 1080], fps=20)
        _, found, used = self.measured(slow, slow)
        self.assertEqual(used, 2)
        self.assertTrue(any("encoded" in p for p in found))

    def test_a_different_problem_in_the_second_window_still_fails(self):
        _, found, _ = self.measured(window([180, 360, 1080], freezes=1), window([180, 360, 720]))
        self.assertTrue(any("layers" in p for p in found))


class CpuLimitTest(unittest.TestCase):
    def test_a_cpu_limited_sender_may_shrink_every_layer_and_its_rate(self):
        shrunk = window([120, 240, 720], fps=20, viewer=20, limit="cpu")
        self.assertEqual(cq.problems("1080p", shrunk), [])

    def test_the_same_shrink_without_a_cpu_limit_fails(self):
        self.assertTrue(any("layers" in p for p in cq.problems("1080p", window([120, 240, 720]))))

    def test_a_bandwidth_limit_is_not_excused(self):
        self.assertTrue(cq.problems("1080p", window([120, 240, 720], limit="bandwidth")))

    def test_a_cpu_limited_sender_still_has_to_publish_every_layer(self):
        lost = window([180, 360], limit="cpu")
        self.assertTrue(any("under CPU limit" in p for p in cq.problems("720p", lost)))

    def test_a_cpu_limited_viewer_freeze_still_fails(self):
        self.assertTrue(any("froze" in p for p in cq.problems("720p", window([180, 360, 720], freezes=1, limit="cpu"))))


def enc(rid, bitrate, fps, scale):
    return {"rid": rid, "maxBitrate": bitrate, "maxFramerate": fps, "scale": scale, "active": True}


def ladder(top_bitrate, top_fps, tiers=3):
    low = [enc("q", 160000, 15, 2 ** (tiers - 1) * 2), enc("h", 450000, 20, 2 ** (tiers - 1))]
    return low[: tiers - 1] + [enc("f", top_bitrate, top_fps, 1)]


class EncodingTest(unittest.TestCase):
    def test_the_top_layer_is_the_one_not_scaled_down(self):
        self.assertEqual(cq.top_encoding(ladder(2500000, 30)), (2500000, 30))

    def test_a_missing_scale_counts_as_full_size(self):
        self.assertEqual(cq.top_encoding([{"rid": "f", "maxBitrate": 5, "maxFramerate": 6}]), (5, 6))

    def test_no_sender_has_no_top_layer(self):
        self.assertIsNone(cq.top_encoding([]))

    def test_each_quality_matches_its_budget(self):
        self.assertEqual(cq.encoding_problems("360p", ladder(600000, 30, tiers=2)), [])
        self.assertEqual(cq.encoding_problems("720p", ladder(2500000, 30)), [])
        self.assertEqual(cq.encoding_problems("1080p", ladder(4500000, 30)), [])

    def test_livekit_presets_are_named(self):
        self.assertIn("1700000", cq.encoding_problems("720p", ladder(1700000, 30))[0])
        self.assertTrue(cq.encoding_problems("1080p", ladder(3000000, 30)))
        self.assertTrue(cq.encoding_problems("360p", ladder(450000, 20, tiers=2)))

    def test_a_wrong_frame_rate_alone_fails(self):
        self.assertTrue(cq.encoding_problems("720p", ladder(2500000, 20)))

    def test_no_encodings_fail(self):
        self.assertTrue(cq.encoding_problems("720p", []))


class RestartTest(unittest.TestCase):
    def stalled_stream(self):
        """Frames flow, stop for 3 s (the republish) and resume on a new ssrc with the new size."""
        rows = []
        for t in range(12):
            decoded = t * 30 if t < 4 else 4 * 30
            old = [inbound(9, decoded)]
            new = [inbound(10, (t - 7) * 30)] if t >= 8 else []
            top = out(2, "f", 720, 0) if t < 8 else out(5, "f", 360, (t - 8) * 30)
            rows.append({"t": float(t), "out": [top], "in": old + new})
        return rows

    def test_the_gap_is_the_longest_stretch_with_no_new_frame(self):
        self.assertEqual(cq.restart_gap(self.stalled_stream()), 4.0)

    def test_an_unbroken_stream_has_a_step_sized_gap(self):
        self.assertEqual(cq.restart_gap(window([180], seconds=5)), 1.0)

    def test_the_change_is_applied_once_only_the_new_layers_encode(self):
        rows = []
        for t in range(12):
            old = [out(1, "f", 720, min(t, 3) * 30), out(2, "h", 360, t * 30)]
            new = [out(3, "q", 180, (t - 7) * 30), out(4, "h", 360, (t - 7) * 30)]
            rows.append({"t": float(t), "out": old if t < 8 else old[:1] + new, "in": []})
        self.assertEqual(cq.applied_after(rows, [180, 360]), 11.0)

    def test_layers_that_never_match_are_none(self):
        self.assertIsNone(cq.applied_after(window([180, 360, 720]), [180, 360]))


if __name__ == "__main__":
    unittest.main()
