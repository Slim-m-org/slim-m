# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The pages written by hand, with their places filled, and what they say about Slack behind the `slack` switch.

The guide at /move/slack/ is written from `deploy/start/slack-guide.html`. The other pages are written by hand
and hold empty `<!--slack:name-->` places, which are filled while the switch is on and left empty while it is off.
The facts about Slack were read on Slack's own help and terms pages on 2026-12-25; docs/START-PAGES.md lists them.
"""
import re
from pathlib import Path

import compare_table
import site_choice
import site_shell as shell

ROOT = Path(__file__).resolve().parents[2]
GUIDE = ROOT / "deploy/start/slack-guide.html"

PLACES = {
    "index.html": {"home": '\n<p>On Slack? <a href="/move/slack/">Move from Slack</a></p>'},
    "move/index.html": {"move": '\n<p>Moving from Slack? <a href="/move/slack/">Move from Slack</a></p>'},
    "host/index.html": {
        "host-kept": '\n<p class="note kept-slack">You\'re moving from Slack. Set up your Space first, '
                     'then <a href="/move/slack/">bring your export in</a>.</p>',
        "host-next": '\n<li><a href="/move/slack/">Move your Slack workspace over</a>.</li>',
    },
}


def files(switches, site: Path) -> dict[str, str]:
    """The pages written by hand with every place in them filled, and the Slack guide while its switch is on."""
    found: dict[str, str] = {}
    for name, address in shell.WRITTEN.items():
        page = (site / name).read_text(encoding="utf-8")
        for place, text in PLACES.get(name, {}).items():
            page = shell.fill(page, f"slack:{place}", text if switches.slack else "")
        if name == "move/index.html":
            page = shell.fill(page, "compare", compare_table.table(switches.slack))
        if name == "host/index.html":
            page = site_choice.fill_host(page, site_choice.host_systems())
        found[name] = shell.dress(page, address, site, switches.slack)
    if switches.slack:
        found["move/slack/index.html"] = shell.dress(GUIDE.read_text(encoding="utf-8"), "/move/slack/", site, True)
    return found
