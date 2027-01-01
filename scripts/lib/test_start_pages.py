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
from urllib.parse import quote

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
INVITED = Switches(slack=True, invited="https://start.example/")
ALL = Switches(hosting=True, our_bot=True, slack=True, signup=SIGNUP, plans=PLANS)
STATES = {"off": OFF, "hosting": HOSTED, "both": BOTH, "slack": SLACK, "invited": INVITED, "all": ALL}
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

    def test_a_private_test_is_offered_with_its_code_and_without_plans(self) -> None:
        found = [path for path, page in pages(INVITED).items() if "https://start.example/" in links(page)]
        self.assertEqual(sorted(found), ["/start/fresh/server/", "/start/own-bot/server/", "/start/slack/server/"])
        for path in found:
            self.assertIn("You need an invite code.", pages(INVITED)[path])
        for path, page in pages(INVITED).items():
            self.assertNotRegex(page, r"(?i)\bplans?\b|by month", path)
        open_to_all = Switches(hosting=True, signup=SIGNUP, plans=PLANS, invited="https://start.example/")
        self.assertEqual(pages(open_to_all), pages(HOSTED))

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
               "move/index.html": "need time copied privacy steps people bots again undo broken",
               "host/care/index.html": "backup restore update limits moving"}
        for name, anchors in old.items():
            page = (SITE / name).read_text(encoding="utf-8")
            for anchor in anchors.split():
                self.assertIn(f'id="{anchor}"', page, name)
        self.assertIn('href="/host/#broken"', (SITE / "host/care/index.html").read_text(encoding="utf-8"))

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
            for path in found.keys() - {"/start/app/"}:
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
        for name, page in {**built(BOTH), **start_slack.files(BOTH, SITE)}.items():
            # The privacy page covers linking a Slack account, which any server may offer.
            if name.endswith(".html") and name != "privacy/index.html":
                # The app's own button names both places, whatever the site offers.
                seen = re.sub(r"<!--.*?-->", "", page).replace("Move from Discord or Slack", "")
                self.assertNotRegex(seen, r"(?i)slack", name)

    def test_slack_goes_the_way_discord_goes_and_asks_nothing_about_bots(self) -> None:
        off_server, hosted = pages(SLACK), pages(ALL)
        self.assertIn("/host/?from=slack&on=home", links(off_server["/start/slack/server/"]))
        self.assertIn("/start/slack/server/", links(off_server["/start/own/"]))
        self.assertIn("/start/slack/", links(hosted["/start/own/"]))
        self.assertIn(f"{SIGNUP}?from=slack&people=10", links(hosted["/start/slack/plan/"]))
        self.assertNotRegex(hosted["/start/slack/server/"], r"(?i)\bbot\b")

    def test_each_guide_shows_what_comes_over_from_its_own_service_and_says_why(self) -> None:
        for name, other in (("move/index.html", "slack"), ("move/slack/index.html", "discord")):
            page = start_slack.files(SLACK, SITE)[name]
            section = page[page.index("<!--compare-->"):page.index("<!--/compare-->")]
            self.assertNotIn(other, section.lower())
            rows = re.findall(r'<li class="(\w+)">.*?<div>(.*?)</div></li>', section)
            self.assertEqual(len(rows), 14)
            for mark, row in rows:
                said = re.findall(r"<span[^>]*>([^<]+)</span>", row)
                self.assertTrue(said, row)
                self.assertTrue(all(len(words) <= 40 for words in said), row)
                if mark != "yes":
                    self.assertIn("<span>", row)
            # They can be claimed, so the row must not be read as if they came over by themselves.
            claim = next(row for _, row in rows if "Claim" in row)
            self.assertNotIn("Comes over", claim)

    def test_the_step_count_is_true_on_every_route(self) -> None:
        def counts(state: Switches) -> dict[str, str]:
            found = {path: re.search(r"<span>(Step [^<]+)</span></div>", page) for path, page in pages(state).items()}
            return {path: count.group(1) for path, count in found.items() if count}

        self.assertEqual(counts(SLACK), {
            "/start/join/": "Step 2 of 2", "/start/own/": "Step 2 of 3", "/start/fresh/server/": "Step 3 of 3",
            "/start/slack/server/": "Step 3 of 3", "/start/own-bot/server/": "Step 3 of 3"})
        hosted = counts(BOTH)
        self.assertNotIn("/start/own/", hosted)
        self.assertEqual((hosted["/start/fresh/plan/"], hosted["/start/our-bot/plan/"]), ("Step 4 of 4", "Step 5 of 5"))

    def test_the_other_ways_to_install_lead_to_different_headings(self) -> None:
        ways = [link for link in links(pages(SLACK)["/start/app/"]) if "INSTALL.md#" in link]
        self.assertEqual((len(ways), len(set(ways))), (2, 2))

    def test_the_slack_guide_stands_on_its_own(self) -> None:
        written = start_slack.files(SLACK, SITE)
        guide = written["move/slack/index.html"]
        for needed in ('name="description"', 'property="og:title"', 'property="og:image"', 'rel="canonical"'):
            self.assertIn(needed, guide)
        self.assertNotRegex(guide, r"<style|\sstyle=|\son[a-z]+=|<script(?![^>]*src=)|\{\w+\}")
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
            before = start_slack.files(OFF, site)
            for name, text in start_slack.files(SLACK, site).items():
                (site / name).parent.mkdir(parents=True, exist_ok=True)
                (site / name).write_text(text, encoding="utf-8")
            self.assertEqual(start_slack.files(OFF, site), before)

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
        # The host guide always asks its own site for the version.
        self.assertEqual(allowed.group(1).split(), list(dict.fromkeys(["'self'", *needed.split()])))
        self.assertEqual(start_pages.policy_host(BOTH), "https://signup.example")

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
  getElementById: (id) => (at[id] ??= made()) };
require(process.argv[1]);
const out = JSON.parse(process.argv[2]).map((text) => {
  at.invite.value = text;
  at.paste.submit({ preventDefault() {} });
  const said = (one) => (typeof one === "string" ? one : [one.textContent, one.href]);
  return at.found.hidden ? at.wrong.textContent : at[process.argv[3]].children.map(said);
});
console.log(JSON.stringify(out));
"""


@unittest.skipUnless(shutil.which("node"), "needs node")
class PastedInvites(unittest.TestCase):
    def read(self, *pasted: str, hint: bool = False) -> list:
        run = subprocess.run(["node", "-e", FAKE_PAGE, SITE / "home/start.js", json.dumps(pasted), "found-note" if hint else "choices"],
                             capture_output=True, text=True, check=True)
        return json.loads(run.stdout)

    def test_an_invite_opens_in_the_app_or_in_the_web(self) -> None:
        both = [["Open in app", "slimm://join?server=https%3A%2F%2Fchat.example&code=abc234"],
                ["Open in web", "https://chat.example/invite/abc234#web"]]
        for given in self.read("https://chat.example/invite/abc234", "  chat.example/invite/abc234/ ",
                               "https://chat.example/invite/abc234?utm=1#x",
                               "slimm://join?server=https%3A%2F%2Fchat.example&code=abc234",
                               "https://chat.example/app/#/join?server=https%3A%2F%2Fchat.example&code=abc234"):
            self.assertEqual(given, both)

    def test_an_address_opens_in_the_app_or_in_the_web(self) -> None:
        for given, server in zip(self.read("chat.example", "https://chat.example:8443/app/", "localhost:8080"),
                                 ("https://chat.example", "https://chat.example:8443", "http://localhost:8080"), strict=True):
            self.assertEqual(given, [["Open in app", f"slimm://join?server={quote(server, safe='')}"], ["Open in web", f"{server}/#web"]])

    def test_an_address_says_what_to_do_in_an_app_that_does_not_take_it(self) -> None:
        page = pages(OFF)["/start/join/"]
        self.assertRegex(page, r'id="found-bare">[^<]*choose "Connect to a Space"[^<]*</p>')

    def test_the_question_leads_to_the_app_for_every_system_and_to_the_web(self) -> None:
        page = pages(OFF)["/start/join/"]
        self.assertRegex(page, r'<div class="nothing" role="status"><p id="found-note"></p></div>')
        self.assertIn("/home/open-app.js", page)
        self.assertEqual(self.read("https://chat.example/invite/abc234", hint=True), [
            ["Nothing opened? ", ["Get the app", "/start/app/"], " or ", ["Open in web", "https://chat.example/invite/abc234#web"]]])

    def test_an_invite_without_its_code_is_not_taken_for_an_address(self) -> None:
        for text in self.read("https://slim-m.space/invite/", "slim-m.space/invite", "https://chat.example/invite/?utm=1"):
            self.assertEqual(text, "That invite link is cut off. Ask for it again.")

    def test_anything_else_is_answered_in_words(self) -> None:
        for text in self.read("", "abc234", "https://discord.gg/abc", "javascript:alert(1)", "a b", "ftp://chat.example/",
                              "https://me:pw@chat.example/", "https://chat.example/invite/%E0%A4%A", "slimm://join?code=x"):
            self.assertIsInstance(text, str)
            self.assertTrue(text)


if __name__ == "__main__":
    unittest.main()
