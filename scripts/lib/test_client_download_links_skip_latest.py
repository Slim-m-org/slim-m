# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Download links must list client releases: `releases/latest` is whichever release is newest, often a server one without installers."""
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
LINKS = ("crates/slimm-server/src/http/invite_page.rs", "docs/INSTALL.md")


class ClientDownloadLinksTest(unittest.TestCase):
    def test_no_link_points_at_the_latest_release(self):
        for name in LINKS:
            text = (ROOT / name).read_text()
            self.assertNotIn("releases/latest", text, name)
            self.assertIn("releases?q=client-v", text, name)


if __name__ == "__main__":
    unittest.main()
