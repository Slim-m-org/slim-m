# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The table on /move/ of what comes over. Its Slack column is only there while the `slack` switch is on.

A row is short on purpose: what "partly" means stands once in the list below the table.
Each cell is a state and where that was read. `mapping` is docs/discord-compat/mapping.md,
`guide` docs/discord-compat/guide.md; the other names are Slack help pages, listed in docs/START-PAGES.md,
or `import plan`, which has to be read against the import before the switch goes on.
"""
import html

YES, PARTLY, NONE, NO = "yes", "partly", "none", "no"
STATES = {
    YES: ("Comes over", '<path d="M20 6 9 17l-5-5"/>'),
    PARTLY: ("Partly", '<circle cx="12" cy="12" r="9"/><path d="M12 3a9 9 0 0 1 0 18z" fill="currentColor"/>'),
    NONE: ("No such thing there", '<path d="M5 12h14"/>'),
    NO: ("Not copied", '<path d="M18 6 6 18M6 6l12 12"/>'),
}

# The legend has one line on a phone, so it says this one shorter than the cells do.
LEGEND = {NONE: "No such thing"}

# (name, Discord cell, Slack cell); a cell is (state, source). Two halves, side by side where there is room.
HALVES = (
    (
        ("Text channels", (YES, "mapping: Channels, Text"), (YES, "import plan: public channels, archived too")),
        ("Voice channels", (YES, "mapping: Channels, Voice and Stage"), (NONE, "Use huddles in Slack")),
        ("Threads", (PARTLY, "mapping: Channels, archived and locked"), (YES, "import plan: threads")),
        ("Private channels", (YES, "mapping: Permissions, Who can read a channel"),
         (PARTLY, "Export your workspace data; import plan")),
        ("Messages", (YES, "mapping: Messages, id and timestamp"), (PARTLY, "Guide to import and export tools")),
        ("Reactions", (PARTLY, "mapping: Messages, reactions"), (PARTLY, "import plan; FACTS.md, what the .zip holds")),
        ("Files and pictures", (YES, "mapping: Messages, attachments"),
         (PARTLY, "Export your workspace data; import plan")),
    ),
    (
        ("Custom emoji", (YES, "mapping: Emoji and stickers"), (NO, "How to read data exports; import plan")),
        ("Pinned messages", (YES, "mapping: Messages, pinned"), (YES, "import plan: pins")),
        ("Names and pictures", (YES, "mapping: People"), (YES, "import plan: people with name and picture")),
        ("Roles", (PARTLY, "mapping: Roles, Permissions"), (NO, "import plan: only name and picture of people")),
        ("Claim old messages", (YES, "guide: What your people do"), (YES, "the claim codes of slim-m; import plan")),
        ("Bots", (NO, "guide: What is not copied, What your bots need"), (NO, "import plan: apps")),
        ("Direct messages", (NO, "guide: What is not copied"), (NO, "import plan: direct and group messages")),
    ),
)

# (the place the line is about, or None for both; the line)
MEANS = (
    ("Discord", "Threads: archived and locked Discord threads arrive open."),
    ("Slack", "Private channels: only in a full Slack export, which needs approval."),
    ("Slack", "Messages: the Slack Free plan has nothing older than a year."),
    ("Discord", "Reactions: Discord gives totals, not who reacted."),
    ("Slack", "Reactions: the Slack export may not list everyone who reacted."),
    ("Slack", "Files: only while the export links work, and on the Free plan from the last 90 days."),
    ("Slack", "Custom emoji: the Slack export has no pictures of them."),
    ("Discord", "Roles: some Discord rights have no match here."),
    ("Slack", "Roles: you set them up again in your Space."),
    ("Discord", "Bots: many Discord bots keep working through our interface."),
    ("Slack", "Bots: messages from Slack apps arrive as plain messages."),
    (None, "Direct messages: not copied."),
)

REST = "Forums, edits, topics, polls, bans, events, stickers and sounds are not in the table."


def _icon(state: str) -> str:
    return f'<svg class="icon" viewBox="0 0 24 24" aria-hidden="true">{STATES[state][1]}</svg>'


def _half(rows, places, label: str) -> str:
    heads = "".join(f'<th scope="col">{place}</th>' for place in places)
    lines = []
    for name, *cells in rows:
        marks = "".join(f'<td class="{state}">{_icon(state)}<span class="sr">{STATES[state][0]}</span></td>'
                        for state, _ in cells[: len(places)])
        lines.append(f'<tr><th scope="row">{name}</th>{marks}</tr>')
    body = "\n".join(lines)
    return (f'<table aria-label="{label}">\n<thead><tr><th scope="col">What</th>{heads}</tr></thead>\n'
            f"<tbody>\n{body}\n</tbody>\n</table>")


def table(slack: bool) -> str:
    places = ("Discord", "Slack") if slack else ("Discord",)
    used = {state for half in HALVES for _, *cells in half for state, _ in cells[: len(places)]}
    legend = "".join(f'<li class="{state}">{_icon(state)}{LEGEND.get(state, words)}</li>'
                     for state, (words, _) in STATES.items() if state in used)
    halves = "\n".join(_half(rows, places, f"What comes over, part {n}") for n, rows in enumerate(HALVES, 1))
    means = "\n".join(f"<li>{line}</li>" for place, line in MEANS if place is None or place in places)
    guide = ('<a href="#copied">Discord</a> and <a href="/move/slack/#missing">Slack</a> in full'
             if slack else '<a href="#copied">See the full list</a>')
    return f"""
<section id="compare" aria-labelledby="compare-title">
<h2 id="compare-title">What comes over</h2>
<ul class="legend">{legend}</ul>
<div class="compare{'' if slack else ' one'}">
{halves}
</div>
<details>
<summary>What partly means</summary>
<ul>
{means}
</ul>
<p>{REST} {guide}.</p>
</details>
</section>
"""
