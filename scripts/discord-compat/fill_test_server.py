#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Fills the test server on Discord with one of everything the import maps.

    DISCORD_TOKEN_FILE=... DISCORD_GUILD_FILE=... fill_test_server.py [history=1200]

Everything written is invented. It makes its own channels, all named import-*,
and leaves the others alone. Run it again and it only writes more history.
"""

import base64
import io
import math
import random
import struct
import sys
import threading
import wave
import zlib
from datetime import datetime, timezone

from discord_rest import Discord, Refused, from_environment

WORDS = (
    "river lantern copper orbit velvet maple signal harbor quiet ember basil comet drift "
    "pepper anchor mosaic thunder willow ribbon falcon marble cinnamon glacier puzzle"
).split()
TEXT, VOICE, CATEGORY, NEWS, STAGE, FORUM = 0, 2, 4, 5, 13, 15
VIEW, SEND, MANAGE_MESSAGES = 1 << 10, 1 << 11, 1 << 13


def png(side: int, seed: int) -> bytes:
    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    rows = b"".join(
        b"\0" + bytes(v for x in range(side) for v in ((x * seed) % 256, (y * 3) % 256, (x ^ y) % 256))
        for y in range(side)
    )
    head = struct.pack(">IIBBBBB", side, side, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", head) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")


def tone() -> bytes:
    out = io.BytesIO()
    with wave.open(out, "wb") as sound:
        sound.setparams((1, 2, 8000, 0, "NONE", ""))
        points = (int(9000 * math.sin(n / 6)) for n in range(8000))
        sound.writeframes(b"".join(struct.pack("<h", p) for p in points))
    return out.getvalue()


def sentence(rng: random.Random) -> str:
    return " ".join(rng.choice(WORDS) for _ in range(rng.randint(2, 24)))


class Filler:
    def __init__(self, discord: Discord):
        self.discord, self.guild = discord, f"/guilds/{discord.guild}"
        self.failed: list[str] = []

    def attempt(self, what: str, *args, **kwargs):
        """Some things need a boost or a setting; the rest goes on without them."""
        try:
            return self.discord.ask(*args, **kwargs)
        except Refused as why:
            self.failed.append(f"{what}: {why}")
            return None

    def channel(self, name: str, kind: int, **more) -> str | None:
        for known in self.discord.ask("GET", f"{self.guild}/channels"):
            if known["name"] == name and known["type"] == kind:
                return known["id"]
        made = self.attempt(name, "POST", f"{self.guild}/channels", {"name": name, "type": kind, **more})
        if made:
            self.discord.channels.add(made["id"])
        return made and made["id"]

    def say(self, channel: str, content: str = "", files=None, **more) -> dict | None:
        body = {"content": content, "allowed_mentions": {"parse": []}, **more}
        return self.attempt(f"message {list(more)}", "POST", f"/channels/{channel}/messages", body, files=files)

    def community(self):
        about = self.discord.ask("GET", self.guild)
        if "COMMUNITY" in about["features"]:
            return
        rules = self.channel("import-rules", TEXT)
        change = {
            "features": [*about["features"], "COMMUNITY"],
            "verification_level": 1,
            "explicit_content_filter": 2,
            "rules_channel_id": rules,
            "public_updates_channel_id": rules,
        }
        self.attempt("community", "PATCH", self.guild, change)

    def roles(self) -> dict[str, str]:
        known = {r["name"]: r["id"] for r in self.discord.ask("GET", self.guild)["roles"]}
        for name, color, rights, hoist in (
            ("Import Keepers", 0xE91E63, MANAGE_MESSAGES | VIEW | SEND, True),
            ("Import Readers", 0x3498DB, VIEW, False),
            ("Import \u00e9t\u00e9 & c\u00f4t\u00e9", 0, 0, False),
        ):
            if name not in known:
                body = {"name": name, "color": color, "permissions": str(rights), "hoist": hoist, "mentionable": hoist}
                known[name] = self.discord.ask("POST", f"{self.guild}/roles", body)["id"]
        return known

    def pictures(self) -> str | None:
        have = {e["name"]: e["id"] for e in self.discord.ask("GET", self.guild)["emojis"]}
        for name in ("import_blob", "Import_Blob"):
            if name not in have:
                image = "data:image/png;base64," + base64.b64encode(png(64, len(have) + 3)).decode()
                made = self.attempt(name, "POST", f"{self.guild}/emojis", {"name": name, "image": image})
                have[name] = made and made["id"]
        stickers = self.discord.ask("GET", self.guild)["stickers"]
        if not stickers:
            form = {"_form": {"name": "import sticker", "description": "made up", "tags": "wave"}}
            made = self.attempt("sticker", "POST", f"{self.guild}/stickers", form, files=[("s.png", png(320, 5), "image/png")])
            stickers = [made] if made else []
        self.sticker = stickers[0]["id"] if stickers else None
        return have.get("import_blob")

    def everything_once(self, channel: str, roles: dict[str, str], emoji: str | None):
        path = f"/channels/{channel}"
        soon = datetime.now(timezone.utc)
        first = self.say(channel, "**bold** *slanted* __under__ ~~gone~~ `code` ||hidden||\n> quoted\n```py\nprint(1)\n```\n# Large")
        me = first["author"]["id"]
        self.say(
            channel,
            f"for <@{me}> <@&{roles['Import Keepers']}> <#{channel}> <t:{int(soon.timestamp())}:R> @everyone"
            + (f" <:import_blob:{emoji}>" if emoji else ""),
        )
        answer = self.say(channel, "an answer", message_reference={"message_id": first["id"]})
        gone = self.say(channel, "this goes away")
        self.say(channel, "an answer to nothing", message_reference={"message_id": gone["id"]})
        self.discord.ask("DELETE", f"{path}/messages/{gone['id']}")
        self.discord.ask("PATCH", f"{path}/messages/{answer['id']}", {"content": "an answer, corrected"})
        for face in ["%F0%9F%91%8D", "%E2%9D%A4%EF%B8%8F"] + ([f"import_blob:{emoji}"] if emoji else []):
            self.attempt("reaction", "PUT", f"{path}/messages/{first['id']}/reactions/{face}/@me")
        self.attempt("pin", "PUT", f"{path}/messages/pins/{first['id']}")
        self.attempt("pin", "PUT", f"{path}/messages/pins/{answer['id']}")
        self.say(
            channel,
            "three files",
            files=[
                ("picture.png", png(200, 7), "image/png"),
                ("SPOILER_secret.png", png(90, 9), "image/png"),
                ("no\u0308tes \u2116 1.txt", b"made up\n" * 200, "text/plain"),
            ],
            attachments=[{"id": 0, "description": "stripes"}, {"id": 1}, {"id": 2}],
        )
        self.voice_message(channel)
        fields = [{"name": f"field {n}", "value": f"value <@{me}>", "inline": n < 2} for n in range(3)]
        card = {
            "title": "A card",
            "description": "with [a link](https://example.com)",
            "url": "https://example.com/card",
            "color": 0x2ECC71,
            "timestamp": soon.isoformat(),
            "author": {"name": "Somebody", "url": "https://example.com"},
            "footer": {"text": "the end"},
            "fields": fields,
            "image": {"url": "attachment://inside.png"},
        }
        self.say(channel, embeds=[card, {"description": "a second one"}], files=[("inside.png", png(120, 11), "image/png")])
        self.say(channel, "a page: https://example.com/")
        buttons = [
            {"type": 2, "style": 5, "label": "Open", "url": "https://example.com"},
            {"type": 2, "style": 1, "label": "Press", "custom_id": "import-press"},
        ]
        self.say(channel, "buttons", components=[{"type": 1, "components": buttons}])
        layout = [{"type": 17, "components": [{"type": 10, "content": "text in a **container**"}, {"type": 14}, {"type": 10, "content": "and more"}]}]
        self.attempt("layout", "POST", f"{path}/messages", {"flags": 1 << 15, "components": layout})
        choices = [{"poll_media": {"text": "tea", "emoji": {"name": "\U0001f375"}}}, {"poll_media": {"text": "coffee"}}]
        poll = {"question": {"text": "What to drink?"}, "answers": choices, "duration": 24, "allow_multiselect": True}
        asked = self.say(channel, poll=poll)
        self.say(channel, poll={**poll, "question": {"text": "Over already?"}, "allow_multiselect": False})
        self.attempt("end poll", "POST", f"{path}/polls/{asked['id']}/expire") if asked else None
        self.say(channel, message_reference={"type": 1, "message_id": first["id"], "channel_id": channel})
        if self.sticker:
            self.say(channel, "with a sticker", sticker_ids=[self.sticker])
        self.say(channel, "x" * 2000)
        self.say(channel, "\u202eright to left\u202c \u0645\u0631\u062d\u0628\u0627 \u65e5\u672c\u8a9e e\u0301\u0301\u0301")
        self.say(channel, "quietly", flags=1 << 12)
        self.say(channel, "read aloud", tts=True)
        self.threads(channel, first["id"])
        self.webhook(channel, 3)

    def voice_message(self, channel: str):
        wave_points = base64.b64encode(bytes(int(127 + 120 * math.sin(n / 5)) for n in range(120))).decode()
        about = [{"id": 0, "duration_secs": 1.0, "waveform": wave_points}]
        body = {"flags": 1 << 13, "attachments": about}
        files = [("voice-message.wav", tone(), "audio/wav")]
        self.attempt("voice message", "POST", f"/channels/{channel}/messages", body, files=files)

    def threads(self, channel: str, message: str):
        path = f"/channels/{channel}"
        made = [
            self.attempt("thread", "POST", f"{path}/messages/{message}/threads", {"name": "from a message"}),
            self.attempt("loose thread", "POST", f"{path}/threads", {"name": "without a message", "type": 11}),
            self.attempt("private thread", "POST", f"{path}/threads", {"name": "just us", "type": 12}),
        ]
        for thread in filter(None, made):
            self.discord.channels.add(thread["id"])
            for n in range(3):
                self.say(thread["id"], f"inside, number {n}")
        if made[1]:
            self.attempt("archive", "PATCH", f"/channels/{made[1]['id']}", {"archived": True, "locked": True})

    def webhook(self, channel: str, count: int):
        hook = self.attempt("webhook", "POST", f"/channels/{channel}/webhooks", {"name": "Import Hook"})
        for n in range(count if hook else 0):
            body = {"content": f"from outside, {n}", "username": f"Weather {n}", "avatar_url": "https://cdn.discordapp.com/embed/avatars/1.png"}
            self.attempt("webhook message", "POST", f"/webhooks/{hook['id']}/{hook['token']}?wait=true", body)

    def forum(self, channel: str):
        tags = self.discord.ask("GET", f"/channels/{channel}")["available_tags"]
        for n in range(3):
            body = {"name": f"post number {n}", "applied_tags": [tags[0]["id"]] if n and tags else [], "message": {"content": f"the question {n}"}}
            post = self.attempt("post", "POST", f"/channels/{channel}/threads", body)
            if post:
                self.discord.channels.add(post["id"])
                for reply in range(n + 1):
                    self.say(post["id"], f"answer {reply}")

    def history(self, channel: str, count: int, seed: int):
        rng = random.Random(seed)
        last = None
        for n in range(count):
            more = {"message_reference": {"message_id": last}} if last and rng.random() < 0.1 else {}
            files = [("p.png", png(60 + n % 200, 3 + n % 50), "image/png")] if rng.random() < 0.04 else None
            said = self.say(channel, f"{n}: {sentence(rng)}", files=files, **more)
            last = said and said["id"]

    def run(self, count: int):
        roles = self.roles()
        emoji = self.pictures()
        self.community()
        everyone = self.discord.guild
        hidden = [
            {"id": everyone, "type": 0, "allow": "0", "deny": str(VIEW)},
            {"id": roles["Import Keepers"], "type": 0, "allow": str(VIEW | SEND), "deny": "0"},
        ]
        open_group = self.channel("import-open", CATEGORY)
        closed = self.channel("import-closed", CATEGORY, permission_overwrites=hidden)
        fresh = not any(c["name"] == "import-parts" for c in self.discord.ask("GET", f"{self.guild}/channels"))
        parts = self.channel("import-parts", TEXT, parent_id=open_group, topic="One of **everything**", rate_limit_per_user=10)
        long = [self.channel(f"import-history-{n}", TEXT, parent_id=open_group) for n in range(3)]
        self.channel("import-secret", TEXT, parent_id=closed, permission_overwrites=hidden)
        self.channel("import-adults", TEXT, parent_id=closed, nsfw=True)
        self.channel("Import Voice", VOICE, parent_id=open_group, user_limit=7)
        news = self.channel("import-news", NEWS, parent_id=open_group)
        self.channel("Import Stage", STAGE, parent_id=open_group)
        tags = [{"name": "solved"}, {"name": "idea"}]
        forum = self.channel("import-forum", FORUM, parent_id=open_group, topic="Ask here", available_tags=tags)
        if fresh:
            self.everything_once(parts, roles, emoji)
            if news:
                self.say(news, "an announcement")
            if forum:
                self.forum(forum)
        shares = (count, count // 3, count // 3)
        walks = [threading.Thread(target=self.history, args=(c, n, i)) for i, (c, n) in enumerate(zip(long, shares))]
        for walk in walks:
            walk.start()
        for walk in walks:
            walk.join()


def main():
    given = dict(arg.split("=", 1) for arg in sys.argv[1:])
    filler = Filler(from_environment())
    filler.run(int(given.get("history", 1200)))
    for line in filler.failed:
        print("not made:", line)
    limited = sum(1 for shape, _, _ in filler.discord.timings if shape.endswith("429"))
    print(f"{len(filler.discord.timings)} requests, {limited} times over a limit")


if __name__ == "__main__":
    main()
