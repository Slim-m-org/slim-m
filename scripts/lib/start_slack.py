# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What the website says about Slack outside the start pages, all of it behind the `slack` switch.

The guide at /move/slack/ is written from `deploy/start/slack-guide.html`. The other pages are written by hand
and hold empty `<!--slack:name-->` places, which are filled while the switch is on and left empty while it is off.
The facts about Slack were read on Slack's own help and terms pages on 2026-12-25; docs/START-PAGES.md lists them.
"""
import hashlib
import re
from pathlib import Path

import compare_table
import start_words as words

ROOT = Path(__file__).resolve().parents[2]
GUIDE = ROOT / "deploy/start/slack-guide.html"

PLACES = {
    "index.html": {"home": '\n<p>On Slack? <a href="/move/slack/">Move from Slack</a></p>'},
    "move/index.html": {"move": '\n<p>Moving from Slack? <a href="/move/slack/">Move from Slack</a></p>'},
    "host/index.html": {
        "host-kept": '\n<p class="kept-slack">You\'re moving from Slack. Set up your Space first, '
                     'then <a href="/move/slack/">bring your export in</a>.</p>',
        "host-next": '\n<li><a href="/move/slack/">Move your Slack workspace over</a>.</li>',
    },
}


def fill(page: str, name: str, text: str) -> str:
    found, count = re.subn(rf"(<!--slack:{name}-->).*?(<!--/slack:{name}-->)",
                           lambda place: place[1] + text + place[2], page, flags=re.S)
    if count != 1:
        raise ValueError(f"the page needs exactly one place named slack:{name}, it has {count}")
    return found


def fill_table(page: str, table: str) -> str:
    found, count = re.subn(r"(<!--compare-->).*?(<!--/compare-->)", lambda place: place[1] + table + place[2], page, flags=re.S)
    if count != 1:
        raise ValueError(f"the page needs exactly one place for the table, it has {count}")
    return found


def files(switches, site: Path) -> dict[str, str]:
    """Every file the switch decides, by its path below the site's folder."""
    found: dict[str, str] = {}
    for name, places in PLACES.items():
        page = (site / name).read_text(encoding="utf-8")
        for place, text in places.items():
            page = fill(page, place, text if switches.slack else "")
        if name == "move/index.html":
            page = fill_table(page, compare_table.table(switches.slack))
        found[name] = page
    if switches.slack:
        guide = GUIDE.read_text(encoding="utf-8").replace("{header}", words.HEADER).replace("{footer}", words.FOOTER)
        for name in ("base", "home", "guide"):
            digest = hashlib.sha256((site / f"home/{name}.css").read_bytes()).hexdigest()[:8]
            guide = guide.replace(f"{{{name}}}", f"/home/{name}.css?v={digest}")
        found["move/slack/index.html"] = guide
    return found
