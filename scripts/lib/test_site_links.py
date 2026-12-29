# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Every link of the website has a name, leads somewhere, and says clearly when it does not."""
import http.server
import json
import shutil
import subprocess
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock

import site_link_check
import site_links
import start_pages

LINKS = {"repo.home": "https://code.example.org/x", "docs.one": "https://code.example.org/x/one#top"}


def written(folder: str, page: str) -> Path:
    site = Path(folder)
    (site / "index.html").write_text(page, encoding="utf-8")
    return site


class Names(unittest.TestCase):
    def test_the_list_and_the_pages_agree(self) -> None:
        state = start_pages.read_switches(start_pages.START / "switches.toml")
        signups = tuple(filter(None, (state.signup, state.plans, state.invited)))
        self.assertEqual(site_links.problems(site_links.sources(), site_links.listed(), signups), [])

    def test_the_repository_stands_in_the_list_once(self) -> None:
        self.assertEqual(site_links.LIST.read_text(encoding="utf-8").count(site_links.listed()["repo.home"]), 1)

    def test_a_name_is_written_as_a_plain_link_and_a_second_time_changes_nothing(self) -> None:
        page = site_links.fill('<a class="btn" data-link="docs.one">a</a> <code>get <span data-link-text="repo.home"></span></code>'
                               ' <span data-link-text="repo.home">old.example.org</span>', LINKS)
        self.assertEqual(page, '<a class="btn" data-link="docs.one" href="https://code.example.org/x/one#top">a</a>'
                               ' <code>get <span data-link-text="repo.home">https://code.example.org/x</span></code>'
                               ' <span data-link-text="repo.home">code.example.org/x</span>')
        self.assertEqual(site_links.fill(page, LINKS), page)
        moved = {name: address.replace("code.example.org", "new.example.net") for name, address in LINKS.items()}
        self.assertNotIn("code.example.org", site_links.fill(page, moved))

    def test_each_kind_of_mistake_is_named(self) -> None:
        def said(text: str, links: dict[str, str] | None = None) -> str:
            return "\n".join(site_links.problems({"a page": text}, links or {}))

        self.assertIn('a page: the link "docs.two" is not in', said('<a data-link="docs.two">x</a>'))
        self.assertIn("a page: https://other.org/y stands there without a name", said('<a href="https://other.org/y">x</a>'))
        self.assertIn('no page uses "docs.one"', said("", LINKS))
        self.assertIn('"repo.home" leads to https://old.org, but', said('<a data-link="repo.home" href="https://old.org">x</a>', LINKS))
        self.assertIn("is a fixed release", said("", {"app.old": "https://code.example.org/x/releases/download/v1/app.zip"}))
        self.assertEqual(said("https://chat.example.com/healthz http://localhost:8080 https://slim-m.space/host/"), "")
        with self.assertRaisesRegex(ValueError, "docs.two"):
            site_links.fill('<a data-link="docs.two">x</a>', LINKS)


class Files(unittest.TestCase):
    def test_every_link_inside_the_website_and_into_our_documents_works(self) -> None:
        self.assertEqual(site_link_check.internal(), [])
        self.assertGreater(len(site_link_check.used()), 100)

    def test_a_broken_page_section_picture_or_heading_is_named_with_its_page(self) -> None:
        documents = f"{site_links.listed()['repo.home']}/blob/main/docs/INSTALL.md"
        with tempfile.TemporaryDirectory() as folder:
            site = written(folder, f"""<h1 id="here"></h1><a href="#here"></a><a href="#gone"></a><a href="/none/"></a>
<img src="/no.png" srcset="/no-2.webp 2x"><a href="{documents}#fedora"></a><a href="{documents}#gone"></a>""")
            said = "\n".join(site_link_check.internal(site))
        for part in ("no section #gone (on /)", "/none/: there is no such page", "/no.png: there", "/no-2.webp: there", "docs/INSTALL.md has no heading #gone"):
            self.assertIn(part, said)
        self.assertEqual(len(said.splitlines()), 5)

    def test_headings_become_what_github_makes_of_them(self) -> None:
        text = "# One, two & `three`\n## Same\n## Same\n```\n# no heading\n```\n### A [link](x.md)\n"
        self.assertEqual(site_link_check.headings(text), {"one-two--three", "same", "same-1", "a-link"})


class Answers(http.server.BaseHTTPRequestHandler):
    asked: dict[str, int] = {}

    def do_GET(self) -> None:
        self.asked[self.path] = self.asked.get(self.path, 0) + 1
        code = {"/gone": 404, "/robots": 403, "/moved": 302}.get(self.path, 200)
        if self.path == "/shaky" and self.asked[self.path] < 3:
            code = 503
        self.send_response(code)
        if code == 302:
            self.send_header("Location", "/page")
        self.end_headers()
        self.wfile.write(b'<h2 id="part">x</h2>')

    def log_message(self, *_: object) -> None:
        pass


class Network(unittest.TestCase):
    def test_broken_refused_and_shaky_addresses_are_told_apart(self) -> None:
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Answers)
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        at = f"http://127.0.0.1:{server.server_port}"
        with tempfile.TemporaryDirectory() as folder:
            links = "".join(f'<a href="{at}{path}"></a>' for path in ("/page#part", "/page#none", "/gone", "/robots", "/moved#part", "/shaky"))
            broken, refused, count = site_link_check.outside(written(folder, links), pause=0)
        self.assertEqual(count, 6)
        self.assertEqual(broken, [f"{at}/gone: answered 404 (on /)", f"{at}/page#none: the page has no section #none (on /)"])
        self.assertEqual(refused, [f"{at}/robots: answered 403 (on /)"])

    def test_the_server_s_own_addresses_are_asked_and_other_pages_and_mail_are_not(self) -> None:
        with tempfile.TemporaryDirectory() as folder, mock.patch.object(site_link_check, "ask", return_value=("", False)) as ask:
            site_link_check.outside(written(folder, '<a href="/get/linux"></a><a href="/app/"></a><a href="/host/"></a><a href="mailto:a@b.example"></a>'))
        self.assertEqual({call.args[0] for call in ask.call_args_list}, {"https://slim-m.space/get/linux", "https://slim-m.space/app/"})


FAKE = """
const place = { textContent: "0.134.0" };
globalThis.document = { querySelectorAll: () => [place] };
const given = JSON.parse(process.argv[2]);
globalThis.fetch = async () => { if (given === null) throw new Error("away"); return { ok: true, json: async () => given }; };
require(process.argv[1]);
setTimeout(() => console.log(place.textContent), 5);
"""


@unittest.skipUnless(shutil.which("node"), "needs node")
class Version(unittest.TestCase):
    def test_only_a_newer_number_takes_the_place_of_the_written_one(self) -> None:
        for given, shown in (({"version": "0.135.0"}, "0.135.0"), ({"version": "1.0.0"}, "1.0.0"), ({"version": "0.99.9"}, "0.134.0"),
                             ({"version": "0.134.0"}, "0.134.0"), ({"version": "0.135.0; rm"}, "0.134.0"), ({}, "0.134.0"), (None, "0.134.0")):
            run = subprocess.run(["node", "-e", FAKE, site_links.ROOT / "deploy/site/home/version.js", json.dumps(given)],
                                 capture_output=True, text=True, check=True)
            self.assertEqual(run.stdout.strip(), shown, given)


if __name__ == "__main__":
    unittest.main()
