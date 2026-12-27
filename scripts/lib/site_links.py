# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The addresses outside the website, from deploy/start/links.toml.

A page names an address and `fill` writes it: `<a data-link="repo.issues">` gets its href,
and `<span data-link-text="repo.clone">` its text. What is served are plain links.
"""
import functools
import html
import re
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
LIST = ROOT / "deploy/start/links.toml"
OWN = "https://slim-m.space"

NAMED = re.compile(r'\bdata-link="([^"]*)"(?: href="([^"]*)")?')
TEXT = re.compile(r'(<(\w+)(?: [^>]*)? data-link-text="([^"]*)">)([^<]*)(</\2>)')
OUTSIDE = re.compile(r"""https?://(?:[\w-]+\.)+[\w-]+[^\s"'`<>)]*""")
# Made up for the reader to replace, or the website itself.
KNOWN = re.compile(rf"https?://(?:[\w-]+\.)*example(?:\.com)?(?:[:/]|$)|{re.escape(OWN)}(?:[/{{]|$)")
RELEASE_FILE = re.compile(r"/releases/(?:download|tag|latest)|slim-m-(?:client|setup)-")


def read(path: Path = LIST) -> dict[str, str]:
    """Name to address, with `{repository}` and `{file}` filled in."""
    given = tomllib.loads(path.read_text(encoding="utf-8"))
    shared = {"repository": given["repository"]}
    shared["file"] = given["file"].format(**shared)
    return {f"{group}.{name}": address.format(**shared)
            for group, rows in given.items() if isinstance(rows, dict) for name, address in rows.items()}


@functools.cache
def listed() -> dict[str, str]:
    return read()


def fill(page: str, links: dict[str, str] | None = None) -> str:
    links = listed() if links is None else links

    def address(name: str) -> str:
        if name not in links:
            raise ValueError(f'a page names the link "{name}", which is not in deploy/start/links.toml')
        return html.escape(links[name])

    page = NAMED.sub(lambda tag: f'data-link="{tag[1]}" href="{address(tag[1])}"', page)
    # A text that is written without its scheme stays so.
    return TEXT.sub(lambda tag: tag[1] + (address(tag[3]) if "://" in tag[4] or not tag[4] else address(tag[3]).split("://")[1]) + tag[5], page)


def sources() -> dict[str, str]:
    """What an address could stand in: the pages, the templates, the scripts and the words."""
    files = [*(ROOT / "deploy/site").rglob("*.html"), *(ROOT / "deploy/site").rglob("*.js"),
             *(path for path in (ROOT / "deploy/start").iterdir() if path != LIST),
             *(path for pattern in ("start_*.py", "site_*.py", "compare_table.py") for path in (ROOT / "scripts/lib").glob(pattern))]
    return {str(path.relative_to(ROOT)): path.read_text(encoding="utf-8") for path in sorted(files) if path != Path(__file__).resolve()}


def _in_place(place: str, text: str, links: dict[str, str], signup: tuple[str, ...]) -> tuple[list[str], set[str]]:
    """What is wrong in one file, and the names it uses."""
    named = [(name, html.unescape(href)) for name, href in NAMED.findall(text) if "{" not in name]
    named += [(name, "") for _, _, name, _, _ in TEXT.findall(text)]
    found = [f'{place}: the link "{name}" is not in deploy/start/links.toml' for name, _ in named if name not in links]
    found += [f'{place}: "{name}" leads to {href}, but deploy/start/links.toml says {links[name]}; run scripts/build-start-pages.py'
              for name, href in named if name in links and href and href != links[name]]
    bare = TEXT.sub("", NAMED.sub("", text))
    found += [f"{place}: {address} stands there without a name; add it to deploy/start/links.toml and write data-link"
              for address in OUTSIDE.findall(bare) if not KNOWN.match(address) and not address.startswith(signup)]
    return found, {name for name, _ in named}


def problems(texts: dict[str, str], links: dict[str, str], signup: tuple[str, ...] = ()) -> list[str]:
    """What is wrong with the names and addresses in `texts`. `signup` is what switches.toml names besides the list."""
    found, used = [], set()
    for place, text in texts.items():
        wrong, names = _in_place(place, text, links, signup)
        found += wrong
        used |= names
    found += [f'deploy/start/links.toml: no page uses "{name}"' for name in links if name not in used]
    found += [f'deploy/start/links.toml: "{name}" is a fixed release; use /get/<system>' for name, address in links.items() if RELEASE_FILE.search(address)]
    return found
