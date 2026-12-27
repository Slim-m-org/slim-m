# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The numbers on the website are the ones in the code, and its files are there under the right address.

`deploy/site/host/care/` names limits (share sizes, frame rates, bitrates, file size, connections).
They live in Rust and Dart constants, and nobody reads the website while changing one of those.
"""
import hashlib
import html
import json
import math
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SITE = ROOT / "deploy/site"
SHARE = "client/packages/rtc/lib/src/screen_share.dart"
# Rows of index.json in Slim-m-org/slim-addons at commit d3f6563, counted on 2026-12-23: count again when they change.
MODULES_COUNTED = 40


def words(page: str) -> str:
    return re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", " ", (SITE / page).read_text(encoding="utf-8"))))


HOME = words("index.html")
TEXT = words("host/care/index.html")


def one(path: str, pattern: str) -> str:
    """The only match of [pattern] in the file at [path]; a moved constant must be found again by hand."""
    found = re.findall(pattern, (ROOT / path).read_text(encoding="utf-8"), re.S)
    if len(found) != 1:
        raise AssertionError(f"{path}: {len(found)} matches for {pattern!r}")
    return found[0]


def listed(values: list[str], unit: str) -> str:
    """`a, b or c`, each with [unit], as the page writes a choice."""
    words = [value + unit for value in values]
    return ", ".join(words[:-1]) + " or " + words[-1]


def bitrates() -> list[list[int]]:
    """Mbit/s by resolution and frame rate."""
    table = one(SHARE, r"bitrateTable = \[(.*?)\n  \];")
    return [[int(cell) // 1_000_000 for cell in row.split(",")] for row in re.findall(r"\[([\d, ]+)\]", table)]


class HomepageFacts(unittest.TestCase):
    def test_share_sizes_and_frame_rates(self) -> None:
        source = (ROOT / SHARE).read_text(encoding="utf-8")
        sizes = re.findall(r"^  p\d+\(width: \d+, height: (\d+)\)", source, re.M)
        rates = re.findall(r"^  fps\d+\((\d+),", source, re.M)
        self.assertIn(listed(sizes, "p"), TEXT)
        self.assertIn("at " + listed(rates, "") + " fps", TEXT)

        table = bitrates()
        full_hd, sixty = sizes.index("1080"), rates.index("60")
        self.assertIn(f"Up to {table[full_hd][sixty]} Mbit/s for 1080p at 60 fps, "
                      f"up to {table[-1][sixty]} for {sizes[-1]}p at 60", TEXT)

    def test_file_sizes(self) -> None:
        factors = one("crates/slimm-server/src/config/defaults.rs",
                      r"fn default_attachment_max_bytes\(\) -> u64 \{\s*([\d *]+?)\s*\}")
        most = math.prod(int(factor) for factor in factors.split("*"))
        self.assertIn(f"Single file {most / 1024 ** 3:g} GB", TEXT)
        example = int(one("deploy/.env.example", r"\nSLIMM_MAX_TOTAL_ATTACHMENT_BYTES=(\d+)\n"))
        self.assertIn(f"The example settings stop at {example / 1024 ** 3:g} GB", TEXT)

    def test_connections(self) -> None:
        most = one("crates/slimm-server/src/hub.rs", r"const MAX_CONNECTIONS: \w+ = (\d+);")
        self.assertIn(f"Connected at once {most} devices", TEXT)

    def test_custom_emoji(self) -> None:
        store = (ROOT / "crates/slimm-server/src/store/emoji.rs").read_text(encoding="utf-8")
        self.assertNotIn("MAX_CUSTOM_EMOJI", store)
        self.assertIn("Members, messages, emoji No limit. A Space can set its own limit for emoji", TEXT)
        self.assertIn("/space/emoji-limit", (ROOT / "schema/openapi.yaml").read_text(encoding="utf-8"))

    def test_idle_memory_is_the_measured_figure_of_the_version_it_names(self) -> None:
        # The 36 MB are from the 0.128.0 baseline of 2026-12-20, a GitHub ubuntu-24.04 runner with 4 cpus.
        megabytes, version = re.findall(r"uses about (\d+) MB of memory with nobody connected, measured on version ([\d.]+\d)", TEXT)[0]
        baseline = json.loads((ROOT / f"perf/baselines/{version}.json").read_text(encoding="utf-8"))
        idle = next(m["value"] for m in baseline["metrics"] if m["name"] == "idle_rss_musl")
        self.assertAlmostEqual(idle * 1024 / 1_000_000, int(megabytes), delta=0.5)

    def test_module_count_is_the_one_counted_by_hand(self) -> None:
        self.assertIn(f"about {MODULES_COUNTED} modules", HOME)

    def test_every_file_a_page_names_is_there(self) -> None:
        for page in SITE.rglob("*.html"):
            for name in re.findall(r"/home/[\w./-]+\.\w+", page.read_text(encoding="utf-8")):
                self.assertTrue((SITE / name[1:]).is_file(), f"{page.name} names {name}")

    def test_styles_and_scripts_carry_their_own_hash(self) -> None:
        # Cloudflare keeps an old copy for hours, so a changed file needs a new address.
        for page in SITE.rglob("*.html"):
            for name, stamp in re.findall(r"(/home/[\w-]+\.(?:css|js))(?:\?v=(\w+))?", page.read_text(encoding="utf-8")):
                digest = hashlib.sha256((SITE / name[1:]).read_bytes()).hexdigest()[:8]
                self.assertEqual(stamp, digest, f"{page.relative_to(SITE)} has an old address for {name}")


if __name__ == "__main__":
    unittest.main()
