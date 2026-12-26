# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The table on /move/ of what comes over. Its Slack column is only there while the `slack` switch is on.

Each cell is a state, a short note and where that was read. `mapping` is docs/discord-compat/mapping.md,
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

# (name, Discord cell, Slack cell); a cell is (state, note, source).
GROUPS = (
    ("Structure", (
        ("Sections", (YES, "", "mapping: Channels, Category"),
         (NONE, "Each person sorts their own sidebar.", "free version of Slack: custom sections")),
        ("Text channels", (YES, "", "mapping: Channels, Text"), (YES, "", "import plan: public channels, archived too")),
        ("Voice channels", (YES, "Stage channels become voice channels.", "mapping: Channels, Voice and Stage"),
         (NONE, "Calls there are huddles inside channels.", "Use huddles in Slack")),
        ("Forums", (PARTLY, "A channel with a thread for each post.", "mapping: Channels, Forum"),
         (NONE, "", "no forum channel type in the export's list of contents")),
        ("Threads", (PARTLY, "Archived and locked threads arrive open.", "mapping: Channels, threads and archived"),
         (YES, "", "import plan: threads")),
        ("Private channels", (YES, "Nobody can read more than before.", "mapping: Permissions, Who can read a channel"),
         (PARTLY, "Only in a full export, which needs approval.", "Export your workspace data; import plan")),
        ("Topics", (PARTLY, "Cut at 256 characters.", "mapping: Channels, topic"), (YES, "", "import plan: topics")),
    )),
    ("Messages", (
        ("Messages and their dates", (YES, "", "mapping: Messages, id and timestamp"),
         (PARTLY, "The Free plan has nothing older than a year.", "Guide to import and export tools; import plan")),
        ("Edits", (PARTLY, "The latest text, not earlier versions.", "mapping: Messages, edited_timestamp"),
         (PARTLY, "The latest text, not earlier versions.", "How to read data exports; import plan")),
        ("Replies", (YES, "", "mapping: Messages, message_reference"),
         (NONE, "Replies there are threads.", "Use threads to organize discussions")),
        ("Reactions", (PARTLY, "Totals, not who reacted.", "mapping: Messages, reactions"),
         (PARTLY, "The export may not list everyone who reacted.", "import plan; FACTS.md, what the .zip holds")),
        ("Custom emoji", (YES, "", "mapping: Emoji and stickers"),
         (NO, "The export has no pictures of them.", "How to read data exports; import plan")),
        ("Pinned messages", (YES, "", "mapping: Messages, pinned"), (YES, "", "import plan: pins")),
        ("Files and pictures", (YES, "", "mapping: Messages, attachments"),
         (PARTLY, "While the export's links work. Free plan: last 90 days.", "Export your workspace data; import plan")),
        ("Polls", (PARTLY, "Vote totals, not who voted.", "mapping: Messages, poll"),
         (NONE, "Polls there are apps or reactions.", "Create a poll in Slack")),
    )),
    ("People", (
        ("Names and pictures", (YES, "", "mapping: People"), (YES, "", "import plan: people with name and picture")),
        ("Roles and permissions",
         (PARTLY, "Some rights have no match. Role colors are the closest of ten.", "mapping: Roles, Permissions"),
         (NO, "You set up roles in your Space.", "import plan: only name and picture of people")),
        ("Claiming old messages", (YES, "With a claim code, or a linked Discord account where set up.",
                                   "guide: What your people do"),
         (YES, "With a claim code.", "the claim codes of slim-m; import plan")),
        ("Bans", (PARTLY, "Stops claiming the old account. It is not a ban in your Space.", "mapping: People, Bans"),
         (NONE, "Accounts are deactivated there.", "Deactivate a member's account")),
    )),
    ("Extras", (
        ("Bots", (NO, "Many can keep working through our Discord-compatible interface.",
                  "guide: What is not copied, What your bots need"),
         (NO, "Messages from apps arrive as plain messages.", "import plan: apps")),
        ("Webhooks and integrations", (NO, "Their old messages come over.", "mapping: Server, Webhooks"),
         (NO, "", "import plan: apps, workflows")),
        ("Direct messages", (NO, "Bots can't read them.", "guide: What is not copied"),
         (NO, "Also when your export has them.", "import plan: direct and group messages")),
        ("Events", (NO, "The report says how many there were.", "mapping: Server, scheduled events"),
         (NONE, "Events there come from calendar apps.", "Slack help search: no events list of its own")),
        ("Stickers and sounds", (PARTLY, "Sent stickers arrive as pictures. Sounds are not copied.",
                                 "mapping: sticker_items, soundboard"),
         (NONE, "No sticker packs or soundboard.", "Use huddles in Slack; nothing of the kind in the export")),
    )),
)


def _icon(state: str) -> str:
    return f'<svg class="icon" viewBox="0 0 24 24" aria-hidden="true">{STATES[state][1]}</svg>'


def table(slack: bool) -> str:
    places = ("Discord", "Slack") if slack else ("Discord",)
    used, bodies = set(), []
    for group, rows in GROUPS:
        lines = [f'<tr><th class="group" scope="colgroup" colspan="{len(places) + 1}">{group}</th></tr>']
        for name, *cells in rows:
            cells = cells[: len(places)]
            used.update(state for state, _, _ in cells)
            notes = "".join(
                f'<span class="why">{f"{place}: " if slack else ""}{html.escape(note, quote=False)}</span>'
                for place, (_, note, _) in zip(places, cells) if note)
            marks = "".join(
                f'<td class="{state}">{_icon(state)}<span class="sr">{STATES[state][0]}</span></td>'
                for state, _, _ in cells)
            lines.append(f'<tr><th scope="row">{name}{notes}</th>{marks}</tr>')
        bodies.append("<tbody>\n" + "\n".join(lines) + "\n</tbody>")
    legend = "".join(f'<li class="{state}">{_icon(state)}{words}</li>'
                     for state, (words, _) in STATES.items() if state in used)
    heads = "".join(f'<th scope="col">{place}</th>' for place in places)
    title = "What comes over from Discord and from Slack" if slack else "What comes over from Discord"
    return f"""
<section id="compare" aria-labelledby="compare-title">
<h2 id="compare-title">{title}</h2>
<ul class="legend">{legend}</ul>
<div class="table compare">
<table aria-labelledby="compare-title">
<thead><tr><th scope="col">What</th>{heads}</tr></thead>
{chr(10).join(bodies)}
</table>
</div>
</section>
"""
