# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The private audio server must never hand a harness the owner's microphone or speakers."""
import os
import tempfile
import unittest

import private_pulse


class PrivatePulse(unittest.TestCase):
    def test_hardware_is_off_in_the_private_configuration(self):
        with tempfile.TemporaryDirectory() as root:
            env = private_pulse._private_env(root)
            rules = os.path.join(env["XDG_CONFIG_HOME"], "wireplumber", "wireplumber.conf.d")
            with open(os.path.join(rules, "50-no-hardware.conf"), encoding="utf-8") as saved:
                text = saved.read()
            for part in ("hardware.audio", "hardware.bluetooth", "hardware.video-capture"):
                self.assertIn(f"{part} = disabled", text)
            self.assertTrue(env["PIPEWIRE_CONFIG_DIR"].startswith(root))

    def test_real_and_network_devices_are_recognised(self):
        listing = ("1\talsa_input.usb-cam.mono\tPipeWire\n2\traop_sink.mac\tPipeWire\n"
                   "3\tfeed_ann.monitor\tPipeWire\n")
        self.assertEqual(private_pulse._real_devices(listing), ["alsa_input.usb-cam.mono", "raop_sink.mac"])


if __name__ == "__main__":
    unittest.main()
