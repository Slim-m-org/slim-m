#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The person's side of the second check: webhooks, the files of a message, emoji, polls and sounds. Arguments as person.py."""

import json
import pathlib
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from person import KIND, WAIT, Bot, call, people

# View, send, manage messages, manage the server, add reactions, attach files.
RIGHTS = 2 | 4 | 8 | 512 | 1024 | 1 << 15
SAID = {
    "a webhook posts under a name of its own, with a file": (
        "post", {"name": "Mia", "webhook": True, "files": ["note.txt"]}),
    "it changes and reads what it posted": ("edited", ["from very far"] * 2),
    "both lists show it with its token and new name": ("listed", [[["Bridge two", True]]] * 2),
    "deleted webhooks are gone": ("left", 0),
    "files join, stay and are swapped by an edit": (
        "files", [["a.txt", "b.txt", "c.txt"], ["b.txt", "c.txt"], ["d.txt"]]),
    "the embeds of a link are hidden": ("hidden", True),
    "an emoji in text and as a reaction, under its new name": ("emoji", [True, "drop", "drop"]),
    "a deleted emoji is gone": ("emoji left", 0),
    "its own emoji": ("own emoji", ["own"]),
    "hears of a new emoji": ("emoji added", True),
    "hears of its new name": ("emoji renamed", True),
    "hears of its end": ("emoji removed", True),
    "a poll with an emoji": ("poll", ["Lunch?", "\U0001F355Pizza", "Soup"]),
    "who voted stays secret, and the poll ends early": ("poll ended", [50001, True]),
    "a sound, renamed and removed": ("sound", ["Horn", "Trumpet", 1, 0]),
    "no stickers, and none can be added": ("stickers", [0, 0]),
    "hears of webhooks": ("webhook events", 5),
}


def main():
    owner, member = people()
    general = next(c["id"] for c in call("GET", "/channels", token=owner) if c["name"] == "general")
    made = call("POST", "/bots", {"username": f"content-{KIND}", "permissions": RIGHTS}, owner)
    bot, results = Bot(made["token"], "content"), []

    def check(what, found):
        results.append(bool(found))
        print(f"{'ok  ' if found else 'FAIL'} {KIND}: {what}", flush=True)

    def messages():
        found = call("GET", f"/channels/{general}/messages?limit=50", token=member)
        return {m["content"]: m for m in found if m["author_id"] == made["bot"]["user_id"]}

    try:
        until = time.monotonic() + 2 * WAIT
        while not bot.step("done") and time.monotonic() < until:
            time.sleep(0.1)
        for what, (step, wanted) in SAID.items():
            check(what, any(one == {"step": step, "value": wanted} for one in bot.said))
        shown = messages()
        post = shown.get("from very far", {})
        check("people see the name of the post and its file", (
            post.get("webhook_username") == "Mia" and [f["filename"] for f in post["attachments"]] == ["note.txt"]))
        check("a post with nothing but the token", shown.get("by its token", {}).get("webhook_username"))
        check("a deleted post is gone", "gone soon" not in shown)
        check("people see the files as they are now", (
            [f["filename"] for f in shown.get("files", {}).get("attachments", [])] == ["d.txt"]))
        check("no error in the bot", not [one for one in bot.said if one["step"] == "error"])
        print(f"     {KIND} {bot.step('version')}, {sum(results)} of {len(results)}")
        if not all(results):
            print(json.dumps(bot.said, indent=1))
    finally:
        bot.stop()
        call("POST", f"/bots/{made['bot']['user_id']}/revoke", {}, owner)
    sys.exit(0 if all(results) else 1)


if __name__ == "__main__":
    main()
