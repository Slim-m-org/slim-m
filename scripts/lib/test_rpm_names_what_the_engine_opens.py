# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The rpm spec asks for every graphics library that is opened by name.

rpm's ELF scan cannot see these. Without libGLESv2 the installed app ended before
its first window in a Fedora that did not have it for another reason.
"""

import re
import unittest
from pathlib import Path

SPEC = Path(__file__).resolve().parents[2] / "packaging/rpm/slim-m-client.spec"


class RpmNamesWhatTheEngineOpensTest(unittest.TestCase):
    def test_each_graphics_library_is_required(self):
        required = re.findall(r"^Requires:\s+(\S+)", SPEC.read_text(), re.M)
        for library in ("libEGL.so.1", "libGL.so.1", "libGLESv2.so.2"):
            self.assertIn(f"{library}()(64bit)", required)


if __name__ == "__main__":
    unittest.main()
