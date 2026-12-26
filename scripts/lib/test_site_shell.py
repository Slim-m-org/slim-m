# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Every page of the website is the same system: one shell, one style, and a mark for where you are."""
import re
import unittest
from pathlib import Path

import site_shell
import start_pages
import start_slack
from start_pages import Switches

ROOT = Path(__file__).resolve().parents[2]
SITE = ROOT / "deploy/site"
ALL = Switches(hosting=True, our_bot=True, slack=True, signup="/new", plans="/plans.json")


def shown(state: Switches) -> dict[str, str]:
    """Every page by its address, as the switches make it."""
    made = {**start_pages.files(state, SITE), **start_slack.files(state, SITE)}
    return {site_shell.WRITTEN.get(name, "/" + name.removesuffix("index.html")): page
            for name, page in made.items() if name.endswith(".html")}


def bare(page: str) -> str:
    """The page without the span that keeps the name in one piece."""
    return re.sub(r'<span class="nb">([^<]*)</span>', r"\1", page)


class SiteShell(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.pages = {**shown(ALL), **shown(Switches())}

    def test_no_page_on_disk_is_left_out(self) -> None:
        there = {str(page.relative_to(SITE)) for page in SITE.rglob("*.html") if page.relative_to(SITE).parts[0] != "start"}
        self.assertEqual(there - {"move/slack/index.html"}, set(site_shell.WRITTEN))

    def test_every_page_has_the_menu_the_head_and_the_foot(self) -> None:
        self.assertGreater(len(self.pages), 15)
        for address, page in self.pages.items():
            self.assertIn(site_shell.menu(address), page, address)
            self.assertIn(site_shell.foot(address), page, address)
            heads = re.findall(r'<(?:div|section) class="board(?: hero)?">\n<div class="wrap">\n<div class="words">', page)
            self.assertEqual(len(heads), 1, address)
            self.assertEqual(page.count("<h1"), 1, address)
            self.assertEqual(page.count('<svg class="art"'), 0 if address == "/" else 1, address)

    def test_the_menu_marks_where_you_are(self) -> None:
        marked = {address: re.findall(r'<a [^>]*aria-current="(\w+)">([^<]+)</a>', bare(site_shell.menu(address))) for address in self.pages}
        self.assertEqual(marked["/move/"], [("page", "Move to slim-m")])
        self.assertEqual(marked["/host/care/"], [("true", "Host your own")])
        self.assertEqual(marked["/start/app/"], [("page", "Get the app")])
        self.assertEqual(marked["/start/own/"], [("true", "Get started")])
        for address, marks in marked.items():
            self.assertEqual(len(marks), 0 if address in ("/", "/privacy") else 1, address)

    def test_the_foot_is_two_rows_of_three(self) -> None:
        self.assertEqual(site_shell.foot("/").count("<li>"), 6)

    def test_the_name_never_breaks_and_is_wrapped_once(self) -> None:
        for address, page in self.pages.items():
            body = page[page.index("<body>"):]
            seen = re.sub(r"<pre.*?</pre>|<!--.*?-->|<[^>]+>", "", re.sub(r'<span class="nb">.*?</span>|<span>slim-m</span>', "", body), flags=re.S)
            self.assertNotRegex(seen, r"(?<![\w/-])slim-m(?![\w/-])", address)
            self.assertEqual(site_shell.unbroken(page), page, address)
        self.assertEqual(site_shell.unbroken('<pre>cd slim-m</pre><a title="slim-m">x</a>'), '<pre>cd slim-m</pre><a title="slim-m">x</a>')

    def test_a_page_with_a_mark_says_whose_it_is(self) -> None:
        marked = [address for address, page in self.pages.items() if '<svg class="mark"' in page]
        self.assertLessEqual({"/start/own/", "/move/slack/"}, set(marked))
        for address in marked:
            self.assertRegex(self.pages[address], r"Discord is a trademark of", address)

    def test_the_two_guides_for_moving_have_one_switch(self) -> None:
        pages = shown(Switches(slack=True))
        for address in ("/move/", "/move/slack/"):
            switch = re.search(r'<nav class="choice services".*?</nav>', pages[address], re.S).group()
            self.assertEqual(re.findall(r'<a href="([^"]+)"', switch), ["/move/", "/move/slack/"])
            self.assertEqual(re.findall(r'<a href="([^"]+)" aria-current="page"', switch), [address])
            self.assertIn("slim-m is not affiliated with either", bare(pages[address]))
            self.assertIn("""open your Space's menu, then "Space settings" and "Move from Discord or Slack".""", pages[address])
        self.assertNotIn("choice services", shown(Switches())["/move/"])

    def test_every_page_has_the_one_style(self) -> None:
        for address, page in self.pages.items():
            styles = re.findall(r'<link rel="stylesheet" href="/home/([\w-]+\.css)', page)
            self.assertEqual(styles, ["site.css", "plans.css"] if address.endswith("/plan/") else ["site.css"], address)

    def test_a_class_a_page_uses_is_in_the_style(self) -> None:
        style = "".join(path.read_text(encoding="utf-8") for path in (SITE / "home/site.css", ROOT / "deploy/start/plans.css"))
        named = set(re.findall(r"\.([a-z][\w-]*)", re.sub(r"/\*.*?\*/", "", style, flags=re.S)))
        used = {name for page in self.pages.values() for names in re.findall(r'class="([^"]+)"', page) for name in names.split()}
        self.assertEqual(used - named, set())

    def test_the_list_beside_a_guide_names_its_sections(self) -> None:
        for address in site_shell.ART:
            page = self.pages[address]
            rail = page[page.index('<details class="rail">'):page.index("<!--/shell:rail-->")]
            sections = re.findall(r'<section id="([\w-]+)"', page)
            self.assertGreater(len(sections), 4, address)
            self.assertEqual(re.findall(r'href="#([\w-]+)"', rail), sections, address)

    def test_get_the_app_has_a_panel_and_a_link_for_each_system(self) -> None:
        page = self.pages["/start/app/"]
        script, style = ((SITE / "home" / name).read_text(encoding="utf-8") for name in ("choice.js", "site.css"))
        self.assertIn('data-names="linux windows mac iphone android"></script>', page)
        for system in ("linux", "windows", "mac", "iphone", "android"):
            self.assertIn(f'<section class="system" id="{system}" data-for="{system}"', page)
            self.assertIn(f'<a href="#{system}">', page)
            self.assertIn(f'"{system}"', script)
            self.assertIn(f'[data-show="{system}"] [data-for]:not([data-for="{system}"])', style)


if __name__ == "__main__":
    unittest.main()
