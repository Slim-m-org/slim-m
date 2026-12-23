#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The person's side of the check: starts one bot in a container and uses it over slim-m's own API.

usage: person.py <server> <docker network> <discordjs|discordpy> <work folder>
"""

import json
import pathlib
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
import uuid

SERVER, NETWORK, KIND, WORK = sys.argv[1:5]
WAIT = 25
SUBMITTED = set()


class Refused(Exception):
    """The server answered with an error."""


def call(method, path, body=None, token=None):
    headers = {"content-type": "application/json"} if body is not None else {}
    if token:
        headers["authorization"] = f"Bearer {token}"
    data = json.dumps(body).encode() if body is not None else None
    request = urllib.request.Request(SERVER + path, data, headers, method=method)
    try:
        with urllib.request.urlopen(request, timeout=20) as reply:
            text = reply.read()
    except urllib.error.HTTPError as error:
        said = error.read().decode()
        if error.code == 429:
            time.sleep(json.loads(said)["retry_after_seconds"])
            return call(method, path, body, token)
        raise Refused(f"{method} {path}: {error.code} {said}") from error
    return json.loads(text) if text else None


def new_id():
    """A UUIDv7, which Python has only since 3.14."""
    raw = bytearray(int(time.time() * 1000).to_bytes(6, "big") + uuid.uuid4().bytes[:10])
    raw[6], raw[8] = raw[6] & 15 | 0x70, raw[8] & 63 | 0x80
    return str(uuid.UUID(bytes=bytes(raw)))


def people():
    """The owner and a member, made once and kept for the next bot."""
    kept = pathlib.Path(WORK, "people.json")
    if kept.exists():
        return json.loads(kept.read_text())
    for _ in range(100):
        try:
            call("GET", "/healthz")
            break
        except (OSError, Refused, ValueError):
            time.sleep(0.2)

    def join(name, invite=None):
        body = {"username": name, "display_name": name, "password": uuid.uuid4().hex, "device_name": "check"}
        if invite:
            body["invite_code"] = invite
        return call("POST", "/auth/register", body)["access_token"]

    owner = join("owner")
    member = join("member", call("POST", "/invites", {}, owner)["code"])
    kept.write_text(json.dumps([owner, member]))
    return [owner, member]


class Bot:
    def __init__(self, token, script="bot"):
        self.said = []
        self.name = f"{NETWORK}-{KIND}"
        run = {"discordjs": ["node", f"{script}.js"], "discordpy": ["python", "-u", f"{script}.py"],
               "erlpack": ["node", f"{script}.js"]}[KIND]
        subprocess.run(["docker", "rm", "-f", self.name], capture_output=True, check=False)
        self.process = subprocess.Popen(
            ["docker", "run", "--rm", "--name", self.name, "--network", NETWORK, "--cap-drop", "ALL",
             "--security-opt", "no-new-privileges", "--read-only", "--memory", "512m", "--memory-swap", "512m",
             "--pids-limit", "128", "-e", f"API={SERVER}", "-e", f"TOKEN={token}", self.name, *run],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        threading.Thread(target=self.read, daemon=True).start()

    def read(self):
        for line in self.process.stdout:
            try:
                self.said.append(json.loads(line))
            except ValueError:
                self.said.append({"step": "log", "value": line.rstrip()})

    def step(self, name):
        return next((one["value"] for one in self.said if one["step"] == name), None)

    def stop(self):
        subprocess.run(["docker", "rm", "-f", self.name], capture_output=True, check=False)
        # The run ends once its container is gone, and the next round needs the name.
        self.process.wait(timeout=60)


class Checks:
    def __init__(self):
        self.results = []

    def __call__(self, what, test):
        """Waits for the test to find something, says how it went and returns what it found."""
        until = time.monotonic() + WAIT
        while not (found := test()) and time.monotonic() < until:
            time.sleep(0.1)
        self.results.append(bool(found))
        print(f"{'ok  ' if found else 'FAIL'} {KIND}: {what}", flush=True)
        return found


class Chat:
    """The general channel as the member sees it and uses it."""

    def __init__(self, channel, member, bot_user):
        self.channel, self.member, self.bot_user = channel, member, bot_user

    def messages(self):
        return call("GET", f"/channels/{self.channel}/messages?limit=50", token=self.member)

    def shows(self, text):
        return next((m for m in self.messages() if m["author_id"] == self.bot_user and text in m["content"]), None)

    def write(self, text):
        body = {"id": new_id(), "content": text}
        return call("POST", f"/channels/{self.channel}/messages", body, self.member)["id"]

    def press(self, message, control, values=None):
        body = {"id": new_id(), "custom_id": control, **({"values": values} if values else {})}
        call("POST", f"/channels/{self.channel}/messages/{message}/interactions", body, self.member)


def opening(check, chat, bot):
    """What the bot does by itself on arrival; returns the message with the controls."""
    check("connects, registers commands and does its opening round", lambda: bot.step("ready"))
    check("sees nine commands, three people or more and one pin", lambda: (
        bot.step("commands") == 9 and (bot.step("members") or 0) >= 3 and (bot.step("pins") or 0) >= 1))
    card = check("a message of nothing but an embed and controls", lambda: next(
        (m for m in chat.messages() if not m["content"] and m["embeds"] and m["components"]
         and m["author_id"] == chat.bot_user), None))
    check("a file", lambda: next((m for m in chat.messages() if m["attachments"]), None))
    check("an edited message and a reply to it", lambda: chat.shows("final")
          and chat.shows("and an answer")["reply_to_id"])
    check("a deleted message is gone", lambda: not chat.shows("gone soon"))
    return card


def commands(check, chat, bot, card):
    """What a person types, picks and presses."""
    chat.write("hello there")
    check("hears a person", lambda: bot.step("heard") == "hello there")
    call("PUT", f"/messages/{card['id']}/reactions/%F0%9F%91%8D", token=chat.member)
    check("sees a reaction", lambda: bot.step("reaction"))
    typed = chat.write("/roll 20 @owner")
    check("a typed command with options", lambda: chat.shows("rolled a 20-sided die"))
    check("the typed text is gone", lambda: typed not in [m["id"] for m in chat.messages()])
    chat.write("/slow")
    check("a deferred answer and a followup", lambda: chat.shows("Thought about it") and chat.shows("And more"))
    base = f"/channels/{chat.channel}/app-commands"
    offered = {c["name"]: c["id"] for c in call("GET", base, token=chat.member)}
    half = [{"name": "name", "type": 3, "value": "be", "focused": True}]
    check("suggestions while typing", lambda: call(
        "POST", f"{base}/{offered['city']}/suggestions", {"options": half}, chat.member)["choices"]
        == [{"name": "Berlin", "value": "berlin"}])
    me = call("GET", "/me", token=chat.member)["id"]
    call("POST", f"{base}/{offered['Show name']}/run", {"id": new_id(), "target_id": me}, chat.member)
    check("a command from a person's menu", lambda: chat.shows("That is member"))
    chat.press(card["id"], "pick", ["blue"])
    check("a choice from a menu", lambda: chat.shows("Picked blue"))
    chat.press(card["id"], "play")
    check("a button that changes its message", lambda: chat.shows("Played by member"))
    opened = new_id()
    call("POST", f"{base}/{offered['report']}/run", {"id": opened}, chat.member)
    check("a form, filled in", lambda: submit(chat.channel, opened, chat.member)
          and chat.shows("Reported: a leak"))
    layouts(check, chat, lambda name: run(f"{base}/{offered[name]}/run", chat.member), bot, me)
    chat.write("/hand")
    time.sleep(2)
    check("a private answer stays out of the channel", lambda: not chat.shows("Your hand"))


def moderation(check, chat, bot):
    chat.write("!moderate")
    check("a role made, named, given and taken", lambda: bot.step("role") == {
        "name": "Helpers", "color": 0xC75B5B, "hoist": True})
    check("three messages deleted in one go, told once", lambda: bot.step("cleared") and bot.step("bulk") == 3)
    check("cleared reactions are told", lambda: bot.step("reactions gone") and bot.step("emoji gone"))
    check("the audit log says who, whom and why", lambda: any(
        one["why"] == "too loud" and one["who"] == bot.step("guild")["me"] and one["whom"] != one["who"]
        for one in bot.step("audit") or []))
    check("audit entries arrive by themselves", lambda: bot.step("logged"))
    chat.write("!leave")
    check("leaves and is told so", lambda: bot.step("left"))


def main():
    owner, member = people()
    general = next(c["id"] for c in call("GET", "/channels", token=owner) if c["name"] == "general")
    # View, send, manage messages and roles, kick, ban, add reactions, attach files, read the moderation log.
    rights = 2 | 4 | 8 | 32 | 64 | 128 | 512 | 1024 | 1 << 18
    made = call("POST", "/bots", {"username": f"check-{KIND}", "permissions": rights}, owner)
    bot, check = Bot(made["token"]), Checks()
    chat = Chat(general, member, made["bot"]["user_id"])

    try:
        card = opening(check, chat, bot)
        commands(check, chat, bot, card)
        moderation(check, chat, bot)
        errors = [one["value"] for one in bot.said if one["step"] == "error"]
        check("no error in the bot", lambda: not errors)
        print(f"     {KIND} {bot.step('version')}, {sum(check.results)} of {len(check.results)}")
        if not all(check.results):
            print(json.dumps(bot.said, indent=1))
    finally:
        bot.stop()
        call("POST", f"/bots/{made['bot']['user_id']}/revoke", {}, owner)
    sys.exit(0 if all(check.results) else 1)


def run(path, token):
    """Runs a command the way an app that draws every form does."""
    opened = new_id()
    call("POST", path, {"id": opened, "rich_forms": True}, token)
    return opened


def layouts(check, chat, start, bot, me):
    """A laid-out message, pressed and redrawn, and two forms with fields that are not typed in."""

    def fill(opened, body):
        return submit(chat.channel, opened, chat.member, body)

    start("panel")
    laid = check("a laid-out message", lambda: chat.shows("Now playing"))
    pieces = [one["type"] for one in laid.get("layout") or []]
    check("each piece in its place", lambda: pieces == ["text", "container", "gallery", "file"])
    inside = [one["type"] for one in laid["layout"][1]["pieces"]]
    check("a frame with what is in it", lambda: inside == ["section", "divider", "section", "row", "row"])
    check("its own files behind the pictures", lambda: len(laid["attachments"]) == 4
          and laid["layout"][1]["pieces"][0]["thumbnail"]["attachment_id"]
          and laid["layout"][3]["attachment_id"])
    check("an older app sees the same words and controls", lambda: "Take the next round" in laid["content"]
          and all(one in json.dumps(laid["components"]) for one in ("next", "stop", "speed")))
    check("who ran the command", lambda: laid["via_command"]["user_id"] == me and laid["via_command"]["name"] == "panel")
    check("the bot reads its layout back", lambda: bot.step("panel") == [10, 17, 12, 13])
    chat.press(laid["id"], "next")
    check("a button beside a text redraws the layout", lambda: chat.shows("Round 2, by member")
          and len(chat.shows("Round 2")["layout"]) == 4)
    opened = start("survey")
    picked = {"days": ["mon", "sun"], "with": [me], "size": ["l"]}
    check("a form with every kind of field", lambda: fill(
        opened, {"fields": {"why": "fun", "sure": "true"}, "choices": picked})
        and chat.shows("Survey: fun mon,sun member l true"))
    asked = start("places")
    check("a channel and ticks", lambda: fill(asked, {"fields": {}, "choices": {
        "where": [laid["channel_id"]], "extras": ["music", "food"]}}) and chat.shows("Places: general music,food"))


def submit(channel, opened, token, body=None):
    """Fills in the form once it is there; a form that is not open yet is a 404."""
    if opened not in SUBMITTED:
        body = {"id": new_id(), **(body or {"fields": {"what": "a leak"}})}
        try:
            call("POST", f"/channels/{channel}/interactions/{opened}/submit", body, token)
        except Refused:
            return False
        SUBMITTED.add(opened)
    return True


if __name__ == "__main__":
    main()
