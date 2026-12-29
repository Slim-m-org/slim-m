# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Follows every link of the website. `scripts/check-site-links.py` runs it.

`internal` needs no network: pages, files and #sections of the website, and the documents of this repository
with their headings, so a renamed heading fails in the pull request that renames it.
`outside` asks the network, for the rest and for what the slim-m server answers on the same host.
"""
import html
import re
import time
import urllib.error
import urllib.request
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.parse import unquote, urldefrag, urljoin

import site_links

ROOT = Path(__file__).resolve().parents[2]
SITE = ROOT / "deploy/site"
OWN = site_links.OWN
# Answered by the slim-m server on the same host, so there is no file for them.
SERVER = re.compile(rf"{re.escape(OWN)}/(?:app/|get/(?:windows|macos|linux|android))$")
AGENT = "Mozilla/5.0 (X11; Linux x86_64; rv:140.0) Gecko/20100101 Firefox/140.0"
REFUSED = {403, 429}
MOST = 4_000_000


def used(site: Path = SITE) -> dict[str, list[str]]:
    """Every address the pages link to, load or name in a preview, with the pages it is on."""
    found = defaultdict(set)
    for file in site.rglob("*.html"):
        page = "/" + str(file.relative_to(site)).removesuffix("index.html")
        text = re.sub(r"<!--.*?-->", "", file.read_text(encoding="utf-8"), flags=re.S)
        for tag in re.findall(r"<[a-z][^>]*>", text):
            spots = re.findall(r'\b(?:href|src)="([^"]*)"', tag) + re.findall(r'\bcontent="(https?://[^"]*)"', tag)
            for row in re.findall(r'\bsrcset="([^"]*)"', tag):
                spots += [one.split()[0] for one in row.split(",") if one.strip()]
            for spot in spots:
                found[urljoin(OWN + page, html.unescape(spot))].add(page)
    return {address: sorted(pages) for address, pages in found.items()}


def _outside_code(text: str) -> list[str]:
    kept, fence = [], ""
    for line in text.splitlines():
        mark = line[:3]
        if fence:
            fence = "" if mark == fence else fence
        elif mark in ("```", "~~~"):
            fence = mark
        else:
            kept.append(line)
    return kept


def headings(text: str) -> set[str]:
    """The #sections GitHub makes of a document."""
    found: dict[str, int] = {}
    slugs = set(re.findall(r'<a (?:id|name)="([^"]+)"', text))
    for line in _outside_code(text):
        mark, _, title = line.partition(" ")
        if not re.fullmatch(r"#{1,6}", mark):
            continue
        title = title.strip().rstrip("#").rstrip()
        shown = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", title)
        slug = re.sub(r"[^\w\- ]", "", shown.lower()).replace(" ", "-")
        again = found.get(slug, 0)
        found[slug] = again + 1
        slugs.add(f"{slug}-{again}" if again else slug)
    return slugs


def _own(address: str, site: Path) -> str:
    place, section = urldefrag(address)
    path = unquote(place.removeprefix(OWN).split("?")[0]).lstrip("/")
    file = site / path
    if file.is_dir() or not path:
        file /= "index.html"
    if not file.is_file():
        return "there is no such page or file"
    if section and f'id="{section}"' not in file.read_text(encoding="utf-8"):
        return f"the page has no section #{section}"
    return ""


def _document(path: str, section: str, root: Path) -> str:
    file = root / path
    if not file.exists():
        return f"the repository has no {path}"
    if section and section not in headings(file.read_text(encoding="utf-8")):
        return f"{path} has no heading #{section}"
    return ""


def internal(site: Path = SITE, root: Path = ROOT) -> list[str]:
    files = f"{site_links.listed()['repo.home']}/blob/main/"
    broken = []
    for address, pages in sorted(used(site).items()):
        said = ""
        if address.startswith(files):
            path, section = urldefrag(address.removeprefix(files))
            said = _document(path, section, root)
        elif re.match(rf"{re.escape(OWN)}(?:[/?#]|$)", address) and not SERVER.match(address):
            said = _own(address, site)
        if said:
            broken.append(f"{address}: {said} (on {', '.join(pages)})")
    return broken


def _ask(address: str, inside: bool) -> str:
    place, section = urldefrag(address)
    request = urllib.request.Request(place, headers={"User-Agent": AGENT, "Accept": "text/html,*/*", "Accept-Language": "en"})
    with urllib.request.urlopen(request, timeout=25) as answer:
        # A download is only opened, not fetched.
        body = answer.read(MOST).decode("utf-8", "replace") if section and not inside else ""
    if body and not re.search(rf"""\b(?:id|name)=["']?(?:user-content-)?{re.escape(section)}["'\s>]""", body):
        return f"the page has no section #{section}"
    return ""


def ask(address: str, inside: bool = False, pause: float = 3) -> tuple[str, bool]:
    """What is wrong with an address, and whether that is only a site that refuses robots. Asks up to three times."""
    said, refused = "", False
    for turn in range(3):
        if turn:
            time.sleep(pause * turn)
        try:
            said, refused = _ask(address, inside), False
        except urllib.error.HTTPError as error:
            error.close()
            said, refused = f"answered {error.code}", error.code in REFUSED
        except (OSError, ValueError) as error:
            said, refused = f"no answer ({error})", False
        if not said:
            return "", False
    return said, refused


def outside(site: Path = SITE, pause: float = 3) -> tuple[list[str], list[str], int]:
    """The broken addresses, the ones that refused, and how many were asked."""
    files = f"{site_links.listed()['repo.home']}/blob/main/"
    there = {address: pages for address, pages in used(site).items() if SERVER.match(address) or not address.startswith((OWN, "mailto:"))}
    broken, refused = [], []
    with ThreadPoolExecutor(8) as pool:
        # The headings of our own documents are read from the files, GitHub writes them in with a script.
        answers = pool.map(lambda address: ask(address, address.startswith(files), pause), there)
        for (address, pages), (said, robot) in zip(there.items(), answers):
            if said:
                (refused if robot else broken).append(f"{address}: {said} (on {', '.join(pages)})")
    return sorted(broken), sorted(refused), len(there)
