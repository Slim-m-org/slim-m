# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import unittest
from unittest import mock

import e2e_voice_network as net
from e2e_client import Client


class StayOfflineTest(unittest.TestCase):
    def setUp(self):
        for name, value in (("DROP_SECONDS", 0.3), ("EVICTED_GRACE", 0)):
            patcher = mock.patch.object(net, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def test_it_reports_the_eviction_once_the_sfu_drops_the_participant(self):
        with mock.patch.object(net, "sfu_participants", side_effect=[[1, 2], [1]] + [[1]] * 50):
            _, evicted = net._stay_offline_until_evicted("room")
        self.assertTrue(evicted)

    def test_it_reports_no_eviction_when_the_sfu_never_lets_go(self):
        with mock.patch.object(net, "sfu_participants", return_value=[1, 2]):
            _, evicted = net._stay_offline_until_evicted("room")
        self.assertFalse(evicted)


class SoundWithoutSignallingTest(unittest.TestCase):
    def check(self, energy):
        alice, bob = mock.Mock(), mock.Mock()
        with mock.patch.object(net.e2e_audio.AudioProbe, "energy_over", return_value=energy):
            net._sound_arrives_without_signalling(alice, bob)
        return alice, bob

    def test_sound_at_alice_passes_without_asking_her_ring(self):
        alice, bob = self.check(0.35)
        alice.wait_for.assert_not_called()
        bob.wait_for.assert_called_once()

    def test_silence_at_alice_fails(self):
        with self.assertRaisesRegex(AssertionError, "audio energy"):
            self.check(0.0)


class NetworkCutTest(unittest.TestCase):
    def sent(self, act):
        client = Client("alice", 0)
        with mock.patch.object(client, "send", return_value={}) as send:
            act(client)
        return [c.args for c in send.call_args_list]

    def rules(self, act):
        return [p["matchedNetworkConditions"] for method, *rest in self.sent(act)
                if method.endswith("ByRule") for p in rest]

    def test_a_media_cut_loses_every_webrtc_packet(self):
        (rule,), = self.rules(lambda c: c.go_offline(media=True))
        self.assertEqual(rule["packetLoss"], 100)

    def test_a_signal_cut_leaves_webrtc_alone(self):
        self.assertEqual(self.rules(lambda c: c.go_offline()), [])

    def test_going_online_clears_the_rule(self):
        self.assertEqual(self.rules(lambda c: c.go_online()), [[]])


if __name__ == "__main__":
    unittest.main()
