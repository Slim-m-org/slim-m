# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The pages written by hand, with their places filled, and what they say about Slack behind the `slack` switch.

The guide at /move/slack/ is written from `deploy/start/slack-guide.html`. The other pages are written by hand
and hold `<!--slack:name-->` places, which say one thing while the switch is on and another, or nothing, while it is off.
The facts about Slack were read on Slack's own help and terms pages on 2026-12-25; docs/START-PAGES.md lists them.
"""
import re
from pathlib import Path

import compare_table
import site_choice
import site_marks
import site_shell as shell

ROOT = Path(__file__).resolve().parents[2]
GUIDE = ROOT / "deploy/start/slack-guide.html"

MOVE_HOME = {
    False: """<h3>Already on Discord?</h3>
<p>Bring your channels, roles and old messages with you. Your Discord server stays as it is. <a href="/move/">How it works</a></p>""",
    True: """<h3>Already on Discord or Slack?</h3>
<p>Bring your channels and old messages with you. What you have there stays as it is. See how it works for <a href="/move/">Discord</a> or <a href="/move/slack/">Slack</a>.</p>""",
}
# What stands in a place while the switch is off, and while it is on.
PLACES = {
    "index.html": {
        "home-link": ("Moving from Discord?", "Moving from Discord or Slack?"),
        "home": (f"\n{MOVE_HOME[False]}\n", f"\n{MOVE_HOME[True]}\n"),
    },
    "move/index.html": {
        "services": ("", site_marks.services("/move/")),
        "marks": ("", site_marks.whose(True)),
    },
    "host/index.html": {
        "host-kept": ("", '\n<p class="note kept-slack">You\'re moving from Slack. Set up your Space first, '
                          'then <a href="/move/slack/">bring your export in</a>.</p>'),
        "host-next": ("", '\n<li><a href="/move/slack/">Move your Slack workspace over</a>.</li>'),
    },
}


def slack_guide(site: Path) -> str:
    page = GUIDE.read_text(encoding="utf-8")
    for place, text in (("slack:services", site_marks.services("/move/slack/")), ("slack:marks", site_marks.whose(True)),
                        ("compare", compare_table.table("Slack"))):
        page = shell.fill(page, place, text)
    return shell.dress(page, "/move/slack/", site, True)


def files(switches, site: Path) -> dict[str, str]:
    """The pages written by hand with every place in them filled, and the Slack guide while its switch is on."""
    found: dict[str, str] = {}
    for name, address in shell.WRITTEN.items():
        page = (site / name).read_text(encoding="utf-8")
        for place, texts in PLACES.get(name, {}).items():
            page = shell.fill(page, f"slack:{place}", texts[switches.slack])
        if name == "move/index.html":
            page = shell.fill(page, "compare", compare_table.table("Discord"))
        if name == "host/index.html":
            page = site_choice.fill_host(page, site_choice.host_systems())
        found[name] = shell.dress(page, address, site, switches.slack)
    if switches.slack:
        found["move/slack/index.html"] = slack_guide(site)
    return found
