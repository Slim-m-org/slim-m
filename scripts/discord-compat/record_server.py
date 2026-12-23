#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Records what the import would read of the test server on Discord.

    DISCORD_TOKEN_FILE=... DISCORD_GUILD_FILE=... record_server.py FOLDER

replay_server.py plays the recording to a real slim-m server. The import itself
asks the owner of the Discord server first, and this does not stand in for that:
it reads the one test server that was made for it, with the test bot.
"""

import json
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from discord_rest import AGENT, Discord, Refused, from_environment

LISTS = ("scheduled-events", "soundboard-sounds", "webhooks", "auto-moderation/rules", "onboarding", "welcome-screen")
CDN = "https://cdn.discordapp.com/"


class Recorder:
    def __init__(self, discord: Discord, folder: Path):
        self.discord, self.folder = discord, folder
        self.guild = f"/guilds/{discord.guild}"
        self.answers: dict[str, object] = {}
        self.messages: dict[str, list] = {}
        self.files: set[str] = set()
        self.addresses: dict[str, str] = {}
        self.pages: list[tuple[int, float, int]] = []
        self.downloads: list[tuple[float, int]] = []
        self.lock = threading.Lock()

    def keep(self, path: str):
        try:
            answer = self.discord.ask("GET", path)
        except Refused as why:
            answer = {"_status": why.status}
        self.answers[path] = answer
        return answer

    def structure(self) -> list[str]:
        guild = self.keep(self.guild)
        if guild.get("icon"):
            self.files.add(f"icons/{guild['id']}/{guild['icon']}.png")
        self.files.update(f"emojis/{e['id']}.{'gif' if e.get('animated') else 'png'}" for e in guild["emojis"])
        for person in self.keep(f"{self.guild}/members?limit=1000"):
            if person["user"].get("avatar"):
                self.files.add(f"avatars/{person['user']['id']}/{person['user']['avatar']}.png")
        self.keep(f"{self.guild}/bans?limit=1000")
        for name in LISTS:
            self.keep(f"{self.guild}/{name}")
        self.forget_tokens(self.answers[f"{self.guild}/webhooks"])
        channels = self.keep(f"{self.guild}/channels")
        threads = self.keep(f"{self.guild}/threads/active")["threads"]
        for channel in channels:
            for which in ("public", "private") if channel["type"] in (0, 5, 15, 16) else ():
                threads += self.keep(f"/channels/{channel['id']}/threads/archived/{which}?limit=100").get("threads", [])
        self.discord.channels.update(t["id"] for t in threads)
        return [c["id"] for c in channels if c["type"] not in (4, 15, 16)] + [t["id"] for t in threads]

    @staticmethod
    def forget_tokens(webhooks):
        for hook in webhooks if isinstance(webhooks, list) else []:
            hook.pop("token", None)
            hook.pop("url", None)

    def history(self, channel: str):
        said, before = [], ""
        while True:
            began = time.monotonic()
            page = self.discord.ask("GET", f"/channels/{channel}/messages?limit=100{before}")
            with self.lock:
                self.pages.append((len(page), time.monotonic() - began, len(json.dumps(page))))
            said += page
            if len(page) < 100:
                break
            before = f"&before={page[-1]['id']}"
        self.messages[channel] = said
        self.keep(f"/channels/{channel}/messages/pins?limit=50")
        self.keep(f"{self.guild}/messages/search?channel_id={channel}&limit=1&include_nsfw=true")
        for message in said:
            self.collect(message)

    def collect(self, message: dict):
        inner = [s["message"] for s in message.get("message_snapshots", [])]
        for part in [message, *inner]:
            self.addresses.update({a["url"].split("?")[0].removeprefix(CDN): a["url"] for a in part.get("attachments", [])})
            for card in part.get("embeds", []):
                for name in ("image", "thumbnail"):
                    url = card.get(name, {}).get("url", "")
                    if url.startswith(CDN):
                        self.addresses[url.split("?")[0].removeprefix(CDN)] = url
        self.files.update(f"stickers/{s['id']}.png" for s in message.get("sticker_items", []) if s["format_type"] < 3)
        author = message["author"]
        if author.get("avatar"):
            self.files.add(f"avatars/{author['id']}/{author['avatar']}.png")

    def download(self, item: tuple[str, str]):
        path, url = item
        target = self.folder / "cdn" / urllib.parse.unquote(path)
        target.parent.mkdir(parents=True, exist_ok=True)
        began = time.monotonic()
        try:
            request = urllib.request.Request(url, headers={"User-Agent": AGENT})
            with urllib.request.urlopen(request, timeout=60) as answer:
                data = answer.read()
        except urllib.error.HTTPError as why:
            print(f"no file at {path}: {why.code}")
            return
        target.write_bytes(data)
        with self.lock:
            self.downloads.append((time.monotonic() - began, len(data)))

    def run(self):
        places = self.structure()
        began = time.monotonic()
        with ThreadPoolExecutor(16) as pool:
            list(pool.map(self.history, places))
        read_in = time.monotonic() - began
        wanted = {path: CDN + path for path in self.files} | self.addresses
        began = time.monotonic()
        with ThreadPoolExecutor(8) as pool:
            list(pool.map(self.download, wanted.items()))
        fetched_in = time.monotonic() - began
        self.folder.mkdir(parents=True, exist_ok=True)
        whole = {"guild": self.discord.guild, "answers": self.answers, "messages": self.messages}
        (self.folder / "recording.json").write_text(json.dumps(whole))
        full = sorted(took for count, took, _ in self.pages if count == 100)
        times = sorted(took for took, _ in self.downloads)
        limited = sum(1 for shape, _, _ in self.discord.timings if shape.endswith("429"))
        result = {
            "channels": len(places),
            "messages": sum(map(len, self.messages.values())),
            "read_seconds": round(read_in, 1),
            "full_pages": len(full),
            "kb_per_full_page": round(sum(s for c, _, s in self.pages if c == 100) / 1024 / max(1, len(full))),
            "files": len(times),
            "file_seconds": round(fetched_in, 1),
            "file_mb": round(sum(size for _, size in self.downloads) / 2**20, 1),
            "times_over_a_limit": limited,
        }
        if times:
            result["file_median_ms"] = round(times[len(times) // 2] * 1000)
        pages = sorted(t for shape, t, size in self.discord.timings if shape.endswith("/messages") and size > 40_000)
        if pages:
            result["page_answer_ms"] = {"median": round(pages[len(pages) // 2] * 1000), "worst": round(pages[-1] * 1000)}
        print(json.dumps(result, indent=1))


if __name__ == "__main__":
    Recorder(from_environment(), Path(sys.argv[1])).run()
