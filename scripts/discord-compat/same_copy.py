#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Tells whether two databases hold the same copy of a Discord server.

    same_copy.py ONE.db OTHER.db

Ids differ between two Spaces, also those inside the text, so messages are compared by place, time, words,
author, answer, files, reactions, votes, cards and pins, channel by channel.
An answer to a message deleted on Discord counts as the same whether that message was copied before or never:
one copy still points to the deleted message, the other keeps its number. against_discord.py checks which it is.
"""

import hashlib
import re
import sqlite3
import sys

ROWS = """
SELECT m.created_at, m.content, m.edited_at, u.username,
       COALESCE((SELECT r.created_at || r.content FROM messages r WHERE r.id = m.reply_to_id AND r.deleted_at IS NULL),
          CASE WHEN m.reply_to_id IS NOT NULL OR EXISTS (SELECT 1 FROM imported_message_extras x
             WHERE x.message_id = m.id AND x.body ->> 'reply_to' IS NOT NULL) THEN 'gone' END),
       (SELECT group_concat(f, ',') FROM (SELECT hex(a.sha256) || a.filename AS f
          FROM message_attachments a WHERE a.message_id = m.id ORDER BY f)),
       (SELECT group_concat(r, ',') FROM (SELECT count AS r
          FROM imported_reactions i WHERE i.message_id = m.id ORDER BY position)),
       (SELECT group_concat(count) FROM (SELECT count FROM imported_poll_votes v
          WHERE v.message_id = m.id ORDER BY position)),
       (SELECT COUNT(*) FROM message_embeds e WHERE e.message_id = m.id),
       (SELECT p.pinned_at FROM pinned_messages p WHERE p.message_id = m.id),
       (SELECT NULLIF(json_remove(x.body, '$.reply_to'), '{}') FROM imported_message_extras x
          WHERE x.message_id = m.id)
  FROM discord_channels d JOIN messages m ON m.channel_id = d.channel_id
  LEFT JOIN users u ON u.id = m.author_id
 WHERE d.snowflake = ? AND m.deleted_at IS NULL ORDER BY m.seq
"""


UUID = re.compile(r"[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}")


def digests(path: str) -> dict[int, tuple[int, str]]:
    db = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    out = {}
    for (channel,) in db.execute("SELECT snowflake FROM discord_channels").fetchall():
        digest, count = hashlib.sha256(), 0
        for row in db.execute(ROWS, (channel,)):
            digest.update(UUID.sub("id", repr(row)).encode())
            count += 1
        out[channel] = (count, digest.hexdigest())
    return out


def main():
    one, other = map(digests, sys.argv[1:3])
    differ = [c for c in one.keys() | other.keys() if one.get(c) != other.get(c)]
    messages = sum(count for count, _ in one.values())
    print(f"{len(one)} channels, {messages} messages, {len(differ)} channels differ")
    for channel in differ[:20]:
        print(channel, one.get(channel, ("missing",))[0], other.get(channel, ("missing",))[0])
    sys.exit(bool(differ))


if __name__ == "__main__":
    main()
