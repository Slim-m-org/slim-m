# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The start pages hold together in every state of the two switches, and show nothing that is switched off."""
import html
import json
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import start_pages
import start_slack
import start_words
from start_pages import Switches
from start_words import SIZES

ROOT = Path(__file__).resolve().parents[2]
SITE = ROOT / "deploy/site"
SIGNUP, PLANS = "https://signup.example/new", "https://signup.example/plans.json"
OFF = Switches()
HOSTED = Switches(hosting=True, signup=SIGNUP, plans=PLANS)
BOTH = Switches(hosting=True, our_bot=True, signup=SIGNUP, plans=PLANS)
SLACK = Switches(slack=True)
ALL = Switches(hosting=True, our_bot=True, slack=True, signup=SIGNUP, plans=PLANS)
STATES = {"off": OFF, "hosting": HOSTED, "both": BOTH, "slack": SLACK, "all": ALL}
# Addresses the slim-m server answers itself, on the same host.
SERVER = re.compile(r"/(app/|get/(windows|macos|linux|android))$")


def built(state: Switches) -> dict[str, str]:
    return start_pages.files(state, SITE)


def pages(state: Switches) -> dict[str, str]:
    return {"/" + name.removesuffix("index.html"): text for name, text in built(state).items() if name.endswith(".html")}


def links(page: str) -> list[str]:
    return [html.unescape(link) for link in re.findall(r'href="([^"]+)"', page)]


class StartPages(unittest.TestCase):
    def test_the_committed_pages_are_what_the_switches_say(self) -> None:
        run = subprocess.run([sys.executable, "-B", ROOT / "scripts/build-start-pages.py", "--check"],
                             capture_output=True, text=True, check=False)
        self.assertEqual(run.returncode, 0, run.stderr)

    def test_nothing_that_is_off_is_in_the_pages(self) -> None:
        for path, page in pages(OFF).items():
            self.assertNotRegex(page, r"(?i)hosted by us|\bour bot\b|plans?\b|sign-up", path)
        self.assertNotIn("home/plans.js", built(OFF))
        for path, page in pages(HOSTED).items():
            self.assertNotRegex(page, r"(?i)\bour bot\b", path)

    def test_the_pages_written_by_hand_never_offer_what_a_switch_decides(self) -> None:
        for page in SITE.rglob("*.html"):
            if "start" not in page.relative_to(SITE).parts:
                self.assertNotRegex(page.read_text(encoding="utf-8"), r"(?i)hosted by us|\bour bot\b|sign-up page", page)

    def test_every_page_has_a_preview_and_a_description(self) -> None:
        written = {name: (SITE / name).read_text(encoding="utf-8")
                   for name in ("index.html", "host/index.html", "host/care/index.html", "move/index.html")}
        for name, page in {**pages(BOTH), **written}.items():
            for needed in ('name="description"', 'property="og:title"', 'property="og:image"', 'rel="canonical"'):
                self.assertIn(needed, page, name)

    def test_the_old_anchors_still_lead_somewhere(self) -> None:
        old = {"index.html": "get host move", "host/index.html": "need rented home install calls invite backup update limits moving broken try",
               "move/index.html": "need time copied privacy steps people bots again undo broken"}
        for name, anchors in old.items():
            page = (SITE / name).read_text(encoding="utf-8")
            for anchor in anchors.split():
                self.assertIn(f'id="{anchor}"', page, name)

    def test_every_link_leads_to_a_page_or_a_file(self) -> None:
        for name, state in STATES.items():
            found = pages(state)
            for path, page in found.items():
                for link in links(page):
                    if link.startswith(("https:", "#", "?")) or SERVER.search(link):
                        continue
                    target = re.split(r"[?#]", link)[0]
                    there = (target in found or (SITE / target[1:]).is_file() or target[1:] in built(state)
                             or f"{target[1:]}index.html" in start_slack.files(state, SITE)
                             or (not target.startswith("/start/") and (SITE / target[1:] / "index.html").is_file()))
                    self.assertTrue(there, f"{name}: {path} leads to {link}")

    def test_every_page_can_be_reached_and_leads_back_to_the_start(self) -> None:
        for name, state in STATES.items():
            found = pages(state)
            seen, waiting = set(), ["/start/"]
            while waiting:
                path = waiting.pop()
                if path in seen or path not in found:
                    continue
                seen.add(path)
                waiting += [re.split(r"[?#]", link)[0] for link in links(found[path])]
            self.assertEqual(seen, set(found), name)
            for path in found:
                steps = 0
                while path != "/":
                    path = re.search(r'class="back" href="([^"]+)"', found[path]).group(1)
                    steps += 1
                    self.assertLess(steps, 8, f"{name}: back goes in a circle")

    def test_the_answers_are_handed_on(self) -> None:
        both = pages(BOTH)
        for way, hints in (("fresh", "from=fresh"), ("our-bot", "from=discord&bot=ours"), ("own-bot", "from=discord&bot=own")):
            self.assertIn(f"{SIGNUP}?{hints}", html.unescape(both[f"/start/{way}/plan/"]))
        self.assertIn("/host/?from=discord&bot=own&on=home", links(pages(OFF)["/start/own-bot/server/"]))
        for size in (*SIZES, start_words.MORE):
            self.assertIn(f"{SIGNUP}?from=fresh&people={size}", links(both["/start/fresh/plan/"]))

    def test_slack_is_nowhere_while_it_is_off(self) -> None:
        for page in SITE.rglob("*.html"):
            seen = re.sub(r"<!--.*?-->", "", page.read_text(encoding="utf-8"))
            self.assertNotRegex(seen, r"(?i)slack", str(page.relative_to(SITE)))
        for name, page in {**built(BOTH), **start_slack.files(BOTH, SITE)}.items():
            if name.endswith(".html"):
                self.assertNotRegex(re.sub(r"<!--.*?-->", "", page), r"(?i)slack", name)

    def test_slack_goes_the_way_discord_goes_and_asks_nothing_about_bots(self) -> None:
        off_server, hosted = pages(SLACK), pages(ALL)
        self.assertIn("/host/?from=slack&on=home", links(off_server["/start/slack/server/"]))
        self.assertIn("/start/slack/server/", links(off_server["/start/own/"]))
        self.assertIn("/start/slack/", links(hosted["/start/own/"]))
        self.assertIn(f"{SIGNUP}?from=slack&people=10", links(hosted["/start/slack/plan/"]))
        self.assertNotRegex(hosted["/start/slack/server/"], r"(?i)\bbot\b")

    def test_the_table_of_what_comes_over_is_short_and_has_a_column_per_place_on_offer(self) -> None:
        for state, places in ((OFF, ["Discord"]), (SLACK, ["Discord", "Slack"])):
            page = start_slack.files(state, SITE)["move/index.html"]
            section = page[page.index('<section id="compare"'):page.index("<!--/compare-->")]
            tables = re.findall(r"<table .*?</table>", section, re.S)
            self.assertEqual(len(tables), 2)
            for table in tables:
                self.assertEqual(re.findall(r'<th scope="col">([^<]+)</th>', table), ["What", *places])
                rows = re.findall(r'<tr><th scope="row">.*</tr>', table)
                self.assertEqual(len(rows), 7)
                for row in rows:
                    self.assertEqual(len(re.findall(r'<td class="\w+">.*?<span class="sr">[^<]+</span></td>', row)), len(places), row)
            means = re.findall(r"<li>[^<]+</li>", section[section.index("<details>"):])
            self.assertTrue(0 < len(means) <= 12)
            self.assertNotIn("<details open", section)

    def test_the_slack_guide_stands_on_its_own(self) -> None:
        written = start_slack.files(SLACK, SITE)
        guide = written["move/slack/index.html"]
        for needed in ('name="description"', 'property="og:title"', 'property="og:image"', 'rel="canonical"',
                       "slim-m is not affiliated with it", start_words.HEADER, start_words.FOOTER):
            self.assertIn(needed, guide)
        self.assertNotRegex(guide, r"<style|\sstyle=|\son[a-z]+=|<script|\{\w+\}")
        for link in links(guide):
            if link.startswith("#"):
                self.assertIn(f'id="{link[1:]}"', guide)
            elif not link.startswith("https:") and not SERVER.search(link):
                target = re.split(r"[?#]", link)[0]
                self.assertTrue(target == "/move/slack/" or (SITE / target[1:]).is_file() or target in pages(SLACK)
                                or (SITE / target[1:] / "index.html").is_file(), link)
        for name in ("index.html", "move/index.html", "host/index.html"):
            self.assertIn('href="/move/slack/"', written[name], name)

    def test_switching_slack_off_again_takes_everything_back(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            site = Path(folder) / "site"
            shutil.copytree(SITE, site)
            for name, text in start_slack.files(SLACK, site).items():
                (site / name).parent.mkdir(parents=True, exist_ok=True)
                (site / name).write_text(text, encoding="utf-8")
            for name, text in start_slack.files(OFF, site).items():
                self.assertEqual(text, (SITE / name).read_text(encoding="utf-8"), name)

    def test_our_bot_needs_hosting_and_hosting_needs_its_addresses(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            file = Path(folder) / "switches.toml"
            for text in ("our_bot = true", "hosting = true", 'hosting = true\nsignup = "http://a.example/"\nplans = "/p"'):
                file.write_text(text, encoding="utf-8")
                with self.assertRaises(ValueError, msg=text):
                    start_pages.read_switches(file)

    def test_the_policy_allows_the_plans_only_while_hosting_is_on(self) -> None:
        policy = re.search(r'Content-Security-Policy "([^"]+)"', (ROOT / "deploy/site/nginx.conf").read_text()).group(1)
        needed = start_pages.policy_host(start_pages.read_switches(ROOT / "deploy/start/switches.toml"))
        allowed = re.search(r"connect-src ([^;]+)", policy)
        self.assertEqual(allowed.group(1) if allowed else "", needed)
        self.assertEqual(start_pages.policy_host(BOTH), "https://signup.example")

    def test_the_pages_written_by_hand_have_the_same_top_and_bottom(self) -> None:
        for name in ("index.html", "host/index.html", "host/care/index.html", "move/index.html"):
            page = (SITE / name).read_text(encoding="utf-8").replace(' aria-current="page"', "")
            self.assertIn(start_words.HEADER, page, name)
            home = '<li><a href="/">Home</a></li>\n'
            self.assertIn(start_words.FOOTER.replace(home, "" if name == "index.html" else home), page, name)

    def test_no_page_has_code_of_its_own(self) -> None:
        for name, page in built(BOTH).items():
            if name.endswith(".html"):
                self.assertNotRegex(page, r"<style|\sstyle=|\son[a-z]+=|<script(?![^>]*src=)", name)


FAKE_PAGE = """
const at = {};
const made = () => ({ dataset: {}, attributes: {}, children: [], classList: { add() {} }, focus() {},
  setAttribute(name, value) { this.attributes[name] = value; },
  addEventListener(name, run) { this[name] = run; }, replaceChildren(...all) { this.children = all; } });
globalThis.document = { documentElement: { dataset: {} }, createElement: made,
  getElementById: (id) => (id === "systems" ? null : (at[id] ??= made())) };
require(process.argv[1]);
const out = JSON.parse(process.argv[2]).map((text) => {
  at.invite.value = text;
  at.paste.submit({ preventDefault() {} });
  return at.found.hidden ? at.wrong.textContent : at.choices.children.map((link) => link.href);
});
console.log(JSON.stringify(out));
"""


@unittest.skipUnless(shutil.which("node"), "needs node")
class PastedInvites(unittest.TestCase):
    def read(self, *pasted: str) -> list:
        run = subprocess.run(["node", "-e", FAKE_PAGE, SITE / "home/start.js", json.dumps(pasted)],
                             capture_output=True, text=True, check=True)
        return json.loads(run.stdout)

    def test_an_invite_opens_its_own_page_or_the_app(self) -> None:
        both = ["https://chat.example/invite/abc234", "slimm://join?server=https%3A%2F%2Fchat.example&code=abc234"]
        for given in self.read("https://chat.example/invite/abc234", "  chat.example/invite/abc234/ ",
                               "https://chat.example/invite/abc234?utm=1#x",
                               "slimm://join?server=https%3A%2F%2Fchat.example&code=abc234",
                               "https://chat.example/app/#/join?server=https%3A%2F%2Fchat.example&code=abc234"):
            self.assertEqual(given, both)

    def test_an_address_opens_the_web_app(self) -> None:
        self.assertEqual(self.read("chat.example", "https://chat.example:8443/app/", "localhost:8080"),
                         [["https://chat.example/app/"], ["https://chat.example:8443/app/"], ["http://localhost:8080/app/"]])

    def test_anything_else_is_answered_in_words(self) -> None:
        for text in self.read("", "abc234", "https://discord.gg/abc", "javascript:alert(1)", "a b", "ftp://chat.example/",
                              "https://me:pw@chat.example/", "https://chat.example/invite/%E0%A4%A", "slimm://join?code=x"):
            self.assertIsInstance(text, str)
            self.assertTrue(text)


if __name__ == "__main__":
    unittest.main()
