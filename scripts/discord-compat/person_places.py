#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The person's side of the check of channels, threads, invites and settings; the bot does most of it.

usage: person_places.py <server> <docker network> <discordjs|discordpy> <work folder>
"""

import json
import pathlib
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from person import KIND, Bot, call, new_id, people  # noqa: E402

COMMAND = {"discordjs": ["node", "places.js"], "discordpy": ["python", "-u", "places.py"]}[KIND]
# View, send, manage messages, channels and roles, invite, react, attach, connect, speak, manage the server.
RIGHTS = 2 | 4 | 8 | 16 | 32 | 256 | 512 | 1024 | 2048 | 4096 | 32768
WAIT = 60


def main():
    owner, member = people()
    made = call("POST", "/bots", {"username": f"places-{KIND}", "permissions": RIGHTS}, owner)
    general = next(c["id"] for c in call("GET", "/channels", token=owner) if c["name"] == "general")
    bot, results = Bot(made["token"], *COMMAND), []

    def check(what, test):
        until = time.monotonic() + WAIT
        while not (found := test()) and not bot.step("error") and time.monotonic() < until:
            time.sleep(0.1)
        results.append(bool(found))
        print(f"{'ok  ' if found else 'FAIL'} {KIND}: {what}", flush=True)

    def looked():
        call("POST", f"/channels/{general}/messages", {"id": new_id(), "content": "seen"}, member)

    def writes_in(name):
        """The member finds the channel, which only an invitation shows, and may write there."""
        channel = next((c for c in call("GET", "/channels", token=member) if c["name"] == name), None)
        return channel and call(
            "POST", f"/channels/{channel['id']}/messages", {"id": new_id(), "content": "hello"}, member)

    try:
        check("opens a ticket the member writes in", lambda: bot.step("ticket") and writes_in(bot.step("ticket")))
        check("edits, moves and deletes channels", lambda: looked() or wait(bot, "channels"))
        check("opens a private thread the member writes in", lambda: bot.step("private thread")
              and writes_in(bot.step("private thread")))
        check("runs threads and a forum", lambda: looked() or wait(bot, "threads"))
        check("makes an invite that works", lambda: bot.step("invite")
              and call("GET", f"/invites/{bot.step('invite')}/check")["usable"])
        check("lists and ends it", lambda: looked() or wait(bot, "invites"))
        check("changes the server and hears of a pin", lambda: bot.step("done"))
        print(f"     {KIND} {bot.step('version')} places, {sum(results)} of {len(results)}")
        for one in bot.said:
            if one["step"] == "waits":
                print(f"     {KIND} waited: {one['value']}")
        if not all(results):
            print(json.dumps(bot.said, indent=1))
    finally:
        bot.stop()
        call("POST", f"/bots/{made['bot']['user_id']}/revoke", {}, owner)
    sys.exit(0 if all(results) else 1)


def wait(bot, step):
    until = time.monotonic() + WAIT / 2
    while not (found := bot.step(step)) and not bot.step("error") and time.monotonic() < until:
        time.sleep(0.1)
    return found


if __name__ == "__main__":
    main()
