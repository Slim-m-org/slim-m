# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A channel row is tapped where it settled, not where it was while the list filled."""

import unittest
from unittest import mock

import e2e_channel_row


class _Client:
    name = "quiet"

    def __init__(self, reads):
        self._reads = list(reads)

    def nodes(self):
        y = self._reads.pop(0) if len(self._reads) > 1 else self._reads[0]
        manage = {"t": "Manage lounge", "x": 200, "y": 0}
        return [manage] if y is None else [manage, {"t": "lounge\n1", "x": 40, "y": y}]


class ChannelRowPointTest(unittest.TestCase):
    def setUp(self):
        patcher = mock.patch.object(e2e_channel_row.time, "sleep")
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_waits_for_a_moving_row(self):
        client = _Client([None, 120, 154, 214, 214])
        self.assertEqual(e2e_channel_row.channel_row_point(client, "lounge"), (40, 214))

    def test_a_missing_row_is_named(self):
        with self.assertRaisesRegex(AssertionError, "lounge"):
            e2e_channel_row.channel_row_point(_Client([None]), "lounge", timeout=0.01)


if __name__ == "__main__":
    unittest.main()
