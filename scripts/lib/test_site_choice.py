# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The host guide asks for the system as soon as there is more than one, and works without a script."""
import re
import unittest
from pathlib import Path

import site_choice

ROOT = Path(__file__).resolve().parents[2]
PAGE = (ROOT / "deploy/site/host/index.html").read_text(encoding="utf-8")
SCRIPT = (ROOT / "deploy/site/home/choice.js").read_text(encoding="utf-8")
SAMPLE = [{"name": name, "title": name.title(), "tried": f"<p>Tried {name}.</p>", "install": f"<p>Box of {name}.</p>"} for name in ("ubuntu", "debian", "arch")]


class SiteChoice(unittest.TestCase):
    def test_a_single_system_leaves_nothing_to_choose(self) -> None:
        page = site_choice.fill_host(PAGE, SAMPLE[:1])
        self.assertIn("<p>Box of ubuntu.</p>", page)
        for part in ("choice.js", 'class="choice"', "data-for", "Your system"):
            self.assertNotIn(part, page)

    def test_every_system_has_a_link_an_address_and_a_named_box(self) -> None:
        page = site_choice.fill_host(PAGE, SAMPLE)
        self.assertIn('data-names="ubuntu debian arch" data-kept="server"', page)
        self.assertLess(page.index("Your system"), page.index('id="need-title"'))
        for one in SAMPLE:
            name = one["name"]
            self.assertIn(f'<a href="#{name}">{one["title"]}</a>', page)
            self.assertEqual(len(re.findall(rf'\bid="{name}"', page)), 1)
            self.assertIn(f'<div data-for="{name}" id="{name}">\n<h4 class="for">{one["title"]}</h4>\n{one["tried"]}\n</div>', page)
            self.assertIn(f'<div data-for="{name}">\n<h4 class="for">{one["title"]}</h4>\n{one["install"]}\n</div>', page)

    def test_outside_the_boxes_the_page_names_no_system(self) -> None:
        plain = re.sub(r"<!--system:(\w+)-->.*?<!--/system:\1-->", "", PAGE, flags=re.S)
        for one in site_choice.host_systems():
            self.assertNotIn(one["title"], plain)

    def test_filling_it_again_changes_nothing(self) -> None:
        several = site_choice.fill_host(PAGE, SAMPLE)
        self.assertEqual(site_choice.fill_host(several, SAMPLE), several)
        self.assertEqual(site_choice.fill_host(several, SAMPLE[:1]), site_choice.fill_host(PAGE, SAMPLE[:1]))

    def test_an_address_of_a_system_is_no_section_of_the_page(self) -> None:
        sections = set(re.findall(r'<section id="([\w-]+)"', PAGE))
        names = [one["name"] for one in site_choice.host_systems()]
        self.assertEqual(len(names), len(set(names)))
        self.assertFalse(sections & set(names))

    def test_the_marks_the_script_reads_are_the_ones_the_page_writes(self) -> None:
        for part in ("dataset.show", ".choice a", "currentScript.dataset"):
            self.assertIn(part, SCRIPT)

    def test_one_path_is_shown_and_the_whole_guide_is_a_click_away(self) -> None:
        kept = (ROOT / "deploy/site/home/kept.js").read_text(encoding="utf-8")
        cards = re.search(r'<ul class="tiles ways">.*?</ul>', PAGE, re.S).group()
        paths = re.findall(r'href="#(\w+)"', cards)
        self.assertIn(f'paths = {str(paths).replace(chr(39), chr(34))}', kept)
        for path in paths:
            self.assertRegex(PAGE, rf'<section id="{path}" class="for-{path}"')
        self.assertIn('<a class="whole" href="/host/?on=all">Show the full guide</a>', PAGE)


if __name__ == "__main__":
    unittest.main()
