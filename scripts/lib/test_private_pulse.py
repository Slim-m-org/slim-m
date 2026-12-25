# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The private sound server must not find a real loudspeaker, neither in the computer nor on the network."""
import os
import tempfile
import unittest

import private_pulse


class PrivateEnvTest(unittest.TestCase):
    def test_every_real_device_is_switched_off(self):
        with tempfile.TemporaryDirectory() as root:
            env = private_pulse._private_env(root)
            config = env["XDG_CONFIG_HOME"]
            self.assertTrue(config.startswith(root))
            with open(os.path.join(config, "wireplumber/wireplumber.conf.d/no-hardware.conf")) as fh:
                self.assertIn("hardware.audio = disabled", fh.read())
            with open(os.path.join(config, "pipewire/pipewire.conf.d/90-no-network-speakers.conf")) as fh:
                self.assertIn("module.raop = false", fh.read())


if __name__ == "__main__":
    unittest.main()
