# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What an ordinary discord.py bot does with webhooks and with the files of its messages."""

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


@bot.event
async def on_ready():
    guild = bot.guilds[0]
    channel = discord.utils.get(guild.text_channels, name="general")
    say("version", discord.__version__)
    for step in (webhooks(guild, channel), files(channel)):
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
