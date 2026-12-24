# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The site's styles and script carry the start of their sha256, since cloudflare keeps an old answer for hours."""
import hashlib
import pathlib
import re
import unittest

SITE = pathlib.Path(__file__).resolve().parents[2] / "deploy" / "site"
LINK = re.compile(r'(?:href|src)="/home/([\w-]+\.(?:css|js))(?:\?v=([0-9a-f]*))?"')


class SiteAssetVersions(unittest.TestCase):
    def test_every_link_names_the_file_as_it_is(self):
        seen = 0
        for page in SITE.rglob("*.html"):
            for name, version in LINK.findall(page.read_text(encoding="utf-8")):
                seen += 1
                digest = hashlib.sha256((SITE / "home" / name).read_bytes()).hexdigest()[:8]
                self.assertEqual(version, digest, f"{page.relative_to(SITE)}: /home/{name}?v={digest}")
        self.assertGreaterEqual(seen, 6)


if __name__ == "__main__":
    unittest.main()
