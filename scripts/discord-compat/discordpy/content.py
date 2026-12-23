# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What an ordinary discord.py bot does with webhooks, the files of its messages, emoji, polls and sounds."""

import base64
import datetime
import io
import json
import os
import traceback

import discord
import yarl
from discord.gateway import DiscordWebSocket

API = os.environ["API"]
discord.http.Route.BASE = f"{API}/api/v10"
DiscordWebSocket.DEFAULT_GATEWAY = yarl.URL(API.replace("http", "ws", 1) + "/gateway/")


def say(step, value=True):
    print(json.dumps({"step": step, "value": value}), flush=True)


def file(name, text):
    return discord.File(io.BytesIO(text.encode()), name)


def names(message):
    return [one.filename for one in message.attachments]


PIXEL = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")
intents = discord.Intents.default()
intents.message_content = True
bot = discord.Client(intents=intents)
seen = {"webhooks": 0}


async def webhooks(guild, channel):
    made = await channel.create_webhook(name="Bridge", reason="check")
    post = await made.send("from far", username="Mia", avatar_url="https://example.org/a.png",
                           file=file("note.txt", "note"), wait=True)
    say("post", {"name": post.author.name, "webhook": post.webhook_id == made.id, "files": names(post)})
    changed = await made.edit_message(post.id, content="from very far")
    read = await made.fetch_message(post.id)
    say("edited", [changed.content, read.content])
    short = await made.send("gone soon", wait=True)
    await made.delete_message(short.id)
    await discord.Webhook.partial(made.id, made.token, client=bot).send("by its token")
    await made.edit(name="Bridge two")
    listed = [await channel.webhooks(), await guild.webhooks()]
    say("listed", [[[one.name, bool(one.token)] for one in some] for some in listed])
    second = await channel.create_webhook(name="Short")
    await second.delete()
    await made.delete()
    say("left", len(await channel.webhooks()))


async def files(channel):
    sent = await channel.send("files", files=[file("a.txt", "a"), file("b.txt", "b")])
    more = await sent.add_files(file("c.txt", "c"))
    kept = await more.remove_attachments(more.attachments[0])
    swapped = await kept.edit(attachments=[file("d.txt", "d")])
    say("files", [names(one) for one in (more, kept, swapped)])
    linked = await channel.send("see https://example.org")
    say("hidden", (await linked.edit(suppress=True)).flags.suppress_embeds)


async def emoji(guild, channel):
    made = await guild.create_custom_emoji(name="blob", image=PIXEL)
    sent = await channel.send(f"emoji {made}")
    await sent.add_reaction(made)
    renamed = await made.edit(name="drop")
    read = await channel.fetch_message(sent.id)
    say("emoji", [sent.content == f"emoji <:blob:{made.id}>", renamed.name, read.reactions[0].emoji.name])
    await made.delete()
    say("emoji left", len(await guild.fetch_emojis()))
    own = await bot.create_application_emoji(name="own", image=PIXEL)
    listed = await bot.fetch_application_emojis()
    await own.delete()
    say("own emoji", [one.name for one in listed])


async def poll(channel):
    asked = discord.Poll(question="Lunch?", duration=datetime.timedelta(hours=2))
    asked.add_answer(text="Pizza", emoji="\N{SLICE OF PIZZA}").add_answer(text="Soup")
    sent = await channel.send(poll=asked)
    say("poll", [sent.poll.question] + [f"{one.emoji or ''}{one.text}" for one in sent.poll.answers])
    try:
        refused = [one async for one in sent.poll.answers[0].voters()]
    except discord.HTTPException as error:
        refused = error.code
    ended = await sent.end_poll()
    say("poll ended", [refused, ended.poll.is_finalized()])


# Ten silent frames of 128 kbit/s at 44.1 kHz.
MP3 = (b"\xff\xfb\x90\x00" + bytes(413)) * 10


async def sounds(guild):
    # The server starts with some of its own.
    before = len(await guild.fetch_soundboard_sounds())
    made = await guild.create_soundboard_sound(name="Horn", sound=MP3)
    renamed = await made.edit(name="Trumpet")
    more = len(await guild.fetch_soundboard_sounds())
    await made.delete()
    left = len(await guild.fetch_soundboard_sounds())
    say("sound", [made.name, renamed.name, more - before, left - before])


async def stickers(guild):
    try:
        refused = await guild.create_sticker(name="wave", description="", emoji="wave", file=file("wave.png", "wave"))
    except discord.HTTPException as error:
        refused = error.code
    say("stickers", [len(await guild.fetch_stickers()), refused])


@bot.event
async def on_guild_emojis_update(_guild, before, after):
    names = {one.id: one.name for one in before}, {one.id: one.name for one in after}
    kind = (len(after) > len(before)) - (len(after) < len(before))
    if kind or names[0] != names[1]:
        say("emoji " + {1: "added", 0: "renamed", -1: "removed"}[kind])


@bot.event
async def on_ready():
    guild = bot.guilds[0]
    channel = discord.utils.get(guild.text_channels, name="general")
    say("version", discord.__version__)
    for step in (webhooks(guild, channel), files(channel), emoji(guild, channel), poll(channel),
                 sounds(guild), stickers(guild)):
        try:
            await step
        except Exception as error:
            say("error", "".join(traceback.format_exception(error)))
    say("done")


@bot.event
async def on_webhooks_update(_channel):
    seen["webhooks"] += 1
    say("webhook events", seen["webhooks"])


bot.run(os.environ["TOKEN"])
