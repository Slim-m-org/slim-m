# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Download links never search or guess: GitHub's `?q=` answers one ancient release, and `releases/latest` is often a server one."""
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
LINKS = (
    "client/packages/app/lib/src/features/auth/widgets/client_too_old_actions.dart",
    "crates/slimm-server/src/http/get_app.rs",
    "crates/slimm-server/src/http/invite_page.rs",
    "docs/INSTALL.md",
)


class ClientDownloadLinksTest(unittest.TestCase):
    def test_no_link_searches_releases_or_takes_the_latest(self):
        for name in LINKS:
            text = (ROOT / name).read_text()
            self.assertNotIn("releases?q=", text, name)
            self.assertNotIn("releases/latest", text, name)
            self.assertIn("/get/", text, name)


if __name__ == "__main__":
    unittest.main()
