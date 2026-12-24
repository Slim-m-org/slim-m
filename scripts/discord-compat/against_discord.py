#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Compares a copy with the made-up Discord it was made from, message by message.

    against_discord.py slimm.db http://127.0.0.1:PORT

It shares no code with the importer: an id here holds the time and the last bits of the id
on Discord, so each message is found again. The few that got another id are in `discord_id_overrides`.
Text that was translated is compared by the original the copy keeps next to it.
Only numbers are held for a whole channel, so a channel of a million messages fits as well.
"""

import json
import sqlite3
import sys
import urllib.request
from array import array
from collections import Counter
from datetime import datetime

from checked import database, loopback

EPOCH = 1_420_070_400_000
MESSAGES = """
SELECT m.fts_rowid, m.created_at, m.content, m.edited_at, p.snowflake, w.username, p.is_webhook, r.id, x.body,
       (SELECT json_group_array(a.filename) FROM (SELECT filename FROM message_attachments
          WHERE message_id = m.id ORDER BY position) a),
       (SELECT json_group_array(json_array(i.emoji, i.count)) FROM (SELECT emoji, count FROM imported_reactions
          WHERE message_id = m.id ORDER BY position) i),
       (SELECT pinned_at FROM pinned_messages WHERE message_id = m.id),
       (SELECT COUNT(*) FROM message_embeds WHERE message_id = m.id),
       (SELECT json_group_array(o.count) FROM (SELECT COALESCE(v.count, 0) AS count FROM poll_options q
          LEFT JOIN imported_poll_votes v ON v.message_id = q.message_id AND v.position = q.position
          WHERE q.message_id = m.id ORDER BY q.position) o)
  FROM messages m LEFT JOIN users u ON u.id = m.author_id LEFT JOIN imported_people p ON p.user_id = u.id
  LEFT JOIN messages r ON r.id = m.reply_to_id AND r.deleted_at IS NULL
  LEFT JOIN imported_message_extras x ON x.message_id = m.id
  LEFT JOIN webhook_message_usernames w ON w.message_id = m.id
 WHERE m.fts_rowid IN (%s)
"""
SAID = (0, 19, 20, 23)
NUMBERS = "SELECT fts_rowid, id FROM messages WHERE channel_id = ? AND deleted_at IS NULL ORDER BY seq"


def ask(address: str):
    with urllib.request.urlopen(address, timeout=60) as answer:
        return json.loads(answer.read())


def millis(when) -> int | None:
    return when and round(datetime.fromisoformat(when.replace("Z", "+00:00")).timestamp() * 1000)


def on_discord(raw: bytes) -> int:
    whole = int.from_bytes(raw, "big")
    return ((whole >> 80) - EPOCH) << 22 | whole & 0x3FFFFF


def pages(base: str, channel: int):
    before = 1 << 62
    while page := ask(f"{base}/_now/{channel}/messages?limit=100&before={before}"):
        yield page
        before = int(page[-1]["id"])


def pins(base: str, channel: int) -> dict[int, int]:
    found, before = {}, ""
    while True:
        page = ask(f"{base}/_now/{channel}/pins?limit=50{before}")
        found |= {int(i["message"]["id"]): millis(i["pinned_at"]) for i in page["items"]}
        if not page["has_more"]:
            return found
        before = f"&before={page['items'][-1]['pinned_at'].replace('+', '%2B')}"


def author_differs(there: dict, person: int, name: str, is_webhook: int):
    author = there["author"]
    if bool(is_webhook) != ("webhook_id" in there):
        yield "kind of author"
    elif is_webhook and name != author["username"]:
        yield "webhook name"
    elif not is_webhook and person != int(author["id"]):
        yield "author"


def files_differ(there: dict, here: list[str]) -> bool:
    parts = [there, *(s["message"] for s in there.get("message_snapshots", []))]
    sent = [a["filename"].removeprefix("SPOILER_") for part in parts for a in part.get("attachments", [])]
    stickers = [s["name"] for s in there.get("sticker_items", [])]
    # A sticker is a picture here, with an ending its name on Discord does not have.
    return here[: len(sent)] + [f.rsplit(".", 1)[0] for f in here[len(sent) :]] != sent + stickers


def votes_of(poll: dict) -> list[int]:
    counts = {c["id"]: c["count"] for c in poll["results"]["answer_counts"]}
    return [counts.get(a["answer_id"], 0) for a in poll["answers"]]


def words_differ(there: dict, content: str, extras: dict):
    said = there["type"] in SAID
    # A line of Discord itself, such as somebody joining, is put into words here, and text inside components too.
    has_text = there["content"] or not there.get("components")
    if said and has_text and extras.get("text", content) != there["content"]:
        yield "text"
    if not said and extras.get("type") != there["type"]:
        yield "kind of line"


def extras_differ(there: dict, extras: dict, embeds, votes: str):
    if there.get("embeds") and not embeds and "embeds" not in extras:
        yield "embeds"
    if "poll" in there and json.loads(votes) != votes_of(there["poll"]):
        yield "poll"
    yield from (part for part in ("components", "sticker_items") if there.get(part) and part not in extras)


def differences(there: dict, here: tuple, pinned: dict):
    """Names every field that is not what Discord says."""
    _, created, content, edited, person, name, is_webhook, _, extras, files, reactions, pin, embeds, votes = here
    extras, snowflake = json.loads(extras or "{}"), int(there["id"])
    if created != (snowflake >> 22) + EPOCH:
        yield "time"
    yield from words_differ(there, content, extras)
    if edited != millis(there.get("edited_timestamp")):
        yield "edited"
    yield from author_differs(there, person, name, is_webhook)
    if files_differ(there, json.loads(files)):
        yield "files"
    if [c for _, c in json.loads(reactions)] != [r["count"] for r in there.get("reactions", [])]:
        yield "reactions"
    if pin != pinned.get(snowflake):
        yield "pin"
    yield from extras_differ(there, extras, embeds, votes)


class Comparison:
    def __init__(self, db: sqlite3.Connection, base: str):
        self.db, self.base = db, base
        self.total, self.fields, self.examples = Counter(), Counter(), {}
        self.renamed = dict(db.execute("SELECT id, snowflake FROM discord_id_overrides WHERE kind = 3"))

    def number(self, id_: bytes) -> int:
        return self.renamed.get(id_) or on_discord(id_)

    def note(self, field: str, *example):
        self.fields[field] += 1
        self.examples.setdefault(field, example)

    def look_at(self, channel: int, id_here: bytes):
        """Compares one channel, a page of a hundred at a time."""
        order, rows = array("Q"), {}
        for row, id_ in self.db.execute(NUMBERS, (id_here,)):
            order.append(self.number(id_))
            rows[order[-1]] = row
        ids, replies, pinned = array("Q"), [], pins(self.base, channel)
        for page in pages(self.base, channel):
            # The first line of a thread only points at the message it hangs off.
            messages = [m for m in page if m["type"] != 21]
            self.total["pointers"] += len(page) - len(messages)
            ids.extend(int(m["id"]) for m in messages)
            replies += self.compare(channel, messages, rows, pinned)
        there = set(ids)
        for reply, original, found in replies:
            if (self.number(found) if found else None) != (original if original in there else None):
                self.note("reply", channel, reply, original, found)
        self.total["on_discord"] += len(ids)
        self.total["here"] += len(order)
        self.total["doubled"] += len(order) - len(rows)
        self.total["missing"] += len(there - rows.keys())
        self.too_many(channel, {id_: rows[id_] for id_ in rows.keys() - there})
        ids.reverse()
        shown = [i for i in order if i in there]
        in_order = shown == [i for i in ids if i in rows]
        self.total["out_of_order"] += sum(a > b for a, b in zip(shown, shown[1:]))
        self.total["channels_in_wrong_order"] += not in_order

    def compare(self, channel: int, messages: list[dict], rows: dict[int, int], pinned: dict):
        """Compares the messages of one page and returns the replies among them."""
        wanted = [rows[int(m["id"])] for m in messages if int(m["id"]) in rows]
        held = {r[0]: r for r in self.db.execute(MESSAGES % ",".join("?" * len(wanted)), wanted)}
        replies = []
        for message in messages:
            id_ = int(message["id"])
            here = held.get(rows.get(id_))
            if not here:
                self.examples.setdefault("missing", (channel, message))
                continue
            for field in differences(message, here, pinned):
                self.note(field, channel, message, here)
            if message["type"] == 19:
                replies.append((id_, int(message["message_reference"]["message_id"]), here[7]))
        return replies

    def too_many(self, channel: int, rows: dict[int, int]):
        for id_, row in rows.items():
            here = next(self.db.execute(MESSAGES % "?", [row]))
            # Where a thread hangs off nothing that is here, a line leads to it.
            is_line = here[2].startswith("*started a thread")
            self.total["lines_to_threads" if is_line else "too_many"] += 1
            if not is_line:
                self.examples.setdefault("too many", (channel, id_, here))


def main():
    db, base = database(sys.argv[1], "ro"), loopback(sys.argv[2])
    known = dict(db.execute("SELECT snowflake, channel_id FROM discord_channels"))
    seen = Comparison(db, base)
    for channel, name in ask(f"{base}/_now"):
        if known.get(channel) is None:
            count = sum(map(len, pages(base, channel)))
            seen.total["channels_not_here"] += 1
            seen.total["in_channels_not_here"] += count
            print("not here:", channel, name, count)
            continue
        seen.look_at(channel, known[channel])
    print(json.dumps({**seen.total, "fields_that_differ": seen.fields}, indent=1))
    for field, example in seen.examples.items():
        print(field, repr(example)[:1500])
    wrong = ("missing", "doubled", "too_many", "out_of_order", "channels_in_wrong_order", "channels_not_here")
    sys.exit(bool(seen.fields) or any(seen.total[w] for w in wrong))


if __name__ == "__main__":
    main()
