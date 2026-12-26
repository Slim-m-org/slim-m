# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The overview of what comes over, on /move/ from Discord and on /move/slack/ from Slack. Each guide shows its own service only.

A row is a mark, and the reason in a few words where there is one, so nothing has to be looked up below.
Each cell also names where that was read. `mapping` is docs/discord-compat/mapping.md,
`guide` docs/discord-compat/guide.md; the other names are Slack help pages, listed in docs/START-PAGES.md,
and `slack` is docs/slack-import.md.
"""

YES, PARTLY, NONE, NO = "yes", "partly", "none", "no"
STATES = {
    YES: ("Comes over", '<path d="M20 6 9 17l-5-5"/>'),
    PARTLY: ("Partly", '<circle cx="12" cy="12" r="9"/><path d="M12 3a9 9 0 0 1 0 18z" fill="currentColor"/>'),
    NONE: ("No such thing there", '<path d="M5 12h14"/>'),
    NO: ("Not copied", '<path d="M18 6 6 18M6 6l12 12"/>'),
}

SERVICES = ("Discord", "Slack")

# (name, Discord cell, Slack cell); a cell is (state, reason or nothing, source).
ROWS = (
    ("Text channels", (YES, "", "mapping: Channels, Text"), (YES, "", "slack: public channel, archived channel")),
    ("Voice channels", (YES, "", "mapping: Channels, Voice and Stage"), (NONE, "Slack has none", "Use huddles in Slack")),
    ("Threads", (PARTLY, "Archived and locked ones arrive open", "mapping: Channels, archived and locked"), (YES, "", "slack: thread")),
    ("Private channels", (YES, "", "mapping: Permissions, Who can read a channel"),
     (PARTLY, "Only with a full export", "Export your workspace data; slack: What comes over")),
    ("Messages", (YES, "", "mapping: Messages, id and timestamp"),
     (PARTLY, "Free plan: the last year only", "Guide to import and export tools")),
    ("Reactions", (PARTLY, "Totals, not who reacted", "mapping: Messages, reactions"),
     (PARTLY, "Totals, not who reacted", "slack: reaction, who reacted")),
    ("Files and pictures", (YES, "", "mapping: Messages, attachments"),
     (PARTLY, "While links work. Free plan: 90 days", "Export your workspace data; slack: What comes over")),
    ("Custom emoji", (YES, "", "mapping: Emoji and stickers"),
     (NO, "No pictures in the export", "How to read data exports; slack: What comes over")),
    ("Pinned messages", (YES, "", "mapping: Messages, pinned"), (YES, "", "slack: pin")),
    ("Names and pictures", (YES, "", "mapping: People"), (YES, "", "slack: person")),
    ("Roles", (PARTLY, "Some rights have no match here", "mapping: Roles, Permissions"),
     (NO, "You set them up again in your Space", "slack: person")),
    ("Claim old messages", (YES, "Once people join", "guide: What your people do"),
     (YES, "Once people join", "slack: People")),
    ("Bots", (NO, "Many keep working through our interface", "guide: What is not copied, What your bots need"),
     (NO, "Their messages arrive as plain ones", "slack: message of an app or bot")),
    ("Direct messages", (NO, "Not copied", "guide: What is not copied"), (NO, "Not copied", "slack: direct and group messages")),
)


def _row(name: str, state: str, reason: str) -> str:
    words, path = STATES[state]
    mark = f'<svg class="icon" viewBox="0 0 24 24" aria-hidden="true">{path}</svg>'
    said = "" if reason and (reason == words or state == YES) else f'<span class="sr">: {words}</span>'
    return f'<li class="{state}">{mark}<div>{name}{said}{f" <span>{reason}</span>" if reason else ""}</div></li>'


def table(place: str) -> str:
    """What comes over whole stands two or more in a line, and below it a line for each thing with a reason."""
    cells = [(name, *row[SERVICES.index(place)][:2]) for name, *row in ROWS]
    whole = "\n".join(_row(*cell) for cell in cells if cell[1] == YES and not cell[2])
    rest = "\n".join(_row(*cell) for state in STATES for cell in cells if cell[1] == state and cell[2])
    return f"""
<div class="panel compare">
<ul class="whole-list">
{whole}
</ul>
<ul>
{rest}
</ul>
</div>
"""
