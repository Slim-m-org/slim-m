# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What ticket, forum, voice and invite bots do with the places of a server, in discord.py's own words."""

import asyncio
import base64
import json
import os
import traceback

import discord
import yarl
from discord.gateway import DiscordWebSocket

API = os.environ["API"]
discord.http.Route.BASE = f"{API}/api/v10"
discord.asset.Asset.BASE = f"{API}/cdn"
DiscordWebSocket.DEFAULT_GATEWAY = yarl.URL(API.replace("http", "ws", 1) + "/gateway/")
ICON = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")

intents = discord.Intents.default()
intents.members = True
client = discord.Client(intents=intents)
heard, looked = [], []


def say(step, value=True):
    print(json.dumps({"step": step, "value": value}), flush=True)


def same(what, given, right):
    if given != right:
        raise AssertionError(f"{what}: {given!r} is not {right!r}")


async def hear(what):
    for _ in range(100):
        if what in heard:
            return
        await asyncio.sleep(0.05)
    raise AssertionError(f"never heard {what}, only {heard}")


async def look(step, value):
    """Waits until the person's side has looked."""
    before = len(looked)
    say(step, value)
    for _ in range(400):
        if len(looked) > before:
            return
        await asyncio.sleep(0.05)


TALK = "Talk about it"


def named(name):
    """Sets the name discord.py files a handler under."""
    def rename(handler):
        handler.__name__ = name
        return handler
    return rename


def listen(name, key):
    @client.event
    @named(f"on_{name}")
    async def on(*args):
        heard.append(f"{name}:{key(*args)}")


for event in ("guild_channel_create", "guild_channel_delete", "thread_create", "thread_delete"):
    listen(event, lambda it: it.name)
for event in ("guild_channel_update", "thread_update", "guild_update"):
    listen(event, lambda _, now: now.name)
for event in ("invite_create", "invite_delete"):
    listen(event, lambda it: it.code)
listen("guild_channel_pins_update", lambda channel, _: channel.name)
listen("thread_member_join", lambda member: member.id)


async def channels(guild, member):
    category = await guild.create_category("Tickets")
    ticket = await guild.create_text_channel("Ticket 1", category=category, topic="Opened by a member", overwrites={
        guild.default_role: discord.PermissionOverwrite(view_channel=False),
        member: discord.PermissionOverwrite(view_channel=True, send_messages=True),
        guild.me: discord.PermissionOverwrite(view_channel=True),
    })
    same("ticket", (ticket.name, ticket.category_id, ticket.topic), ("ticket-1", category.id, "Opened by a member"))
    same("member sees", ticket.permissions_for(member).view_channel, True)
    same("everyone sees", ticket.permissions_for(guild.default_role).view_channel, False)
    await hear("guild_channel_create:Tickets")
    await hear("guild_channel_create:ticket-1")
    await look("ticket", ticket.name)
    await ticket.set_permissions(member, view_channel=True, send_messages=False)
    await ticket.set_permissions(member, overwrite=None)
    ticket = await ticket.edit(name="closed-1", topic="Done", slowmode_delay=10, nsfw=True)
    await hear("guild_channel_update:closed-1")
    same("edited", (ticket.slowmode_delay, ticket.nsfw), (10, True))
    cached = guild.get_channel(ticket.id)
    same("cached", (cached.slowmode_delay, cached.nsfw), (10, True))
    second = await guild.create_text_channel("second", category=category)
    await second.move(beginning=True)
    await second.edit(sync_permissions=True)
    copy = await second.clone(name="copy")
    room = await guild.create_voice_channel("Room of Mia", category=category, user_limit=4)
    same("room", (room.name, room.user_limit), ("Room of Mia", 4))
    for one in (room, copy, second, ticket, category):
        await one.delete()
    await hear("guild_channel_delete:closed-1")
    say("channels")


async def threads(guild, member):
    general = discord.utils.get(guild.text_channels, name="general")
    message = await general.send("Suggestion: more colours")
    talk = await message.create_thread(name=TALK)
    await talk.send("What do you think?")
    same("talk", (talk.name, talk.parent_id, talk.id), (TALK, general.id, message.id))
    await hear(f"thread_create:{TALK}")
    ticket = await general.create_thread(name="Ticket 2", type=discord.ChannelType.private_thread, invitable=False)
    await ticket.add_user(member)
    await hear(f"thread_member_join:{member.id}")
    same("people", len(await ticket.fetch_members()), 2)
    await look("private thread", ticket.name)
    await ticket.edit(name="Closed 2", locked=True, archived=True)
    await hear("thread_update:Closed 2")
    same("active", [thread.name for thread in await guild.active_threads()], [TALK])
    away = [thread.name async for thread in general.archived_threads(private=True)]
    same("away", away, ["Closed 2"])
    await ticket.delete()
    await talk.leave()
    await talk.join()
    await talk.delete()
    await hear(f"thread_delete:{TALK}")
    forum = await guild.create_forum("help")
    post = await forum.create_thread(name="It does not start", content="Since today")
    same("post", (post.thread.name, post.message.content), ("It does not start", "Since today"))
    await post.thread.edit(archived=True)
    await forum.delete()
    say("threads")


async def invites(guild):
    general = discord.utils.get(guild.text_channels, name="general")
    invite = await general.create_invite(max_age=3600, max_uses=2, unique=True, reason="check")
    await hear(f"invite_create:{invite.code}")
    listed = {one.code: one for one in await guild.invites()}[invite.code]
    same("listed", (listed.uses, listed.inviter.id), (0, client.user.id))
    same("read", (await client.fetch_invite(invite.code)).guild.id, guild.id)
    await look("invite", invite.code)
    await invite.delete()
    await hear(f"invite_delete:{invite.code}")
    say("invites")


async def settings(guild):
    before = guild.name
    await guild.edit(name="Renamed", icon=ICON)
    await hear("guild_update:Renamed")
    # The picture is a change of its own there, with an event of its own.
    for _ in range(100):
        if guild.icon:
            break
        await asyncio.sleep(0.05)
    same("icon", len(await guild.icon.read()) > 0, True)
    await guild.edit(name=before, icon=None)
    same("counts", (await client.fetch_guild(guild.id)).approximate_member_count >= 3, True)
    same("preview", (await client.fetch_guild_preview(guild.id)).name, before)
    general = discord.utils.get(guild.text_channels, name="general")
    await (await general.send("pin me")).pin()
    await hear("guild_channel_pins_update:general")
    say("settings")


@client.event
async def on_message(message):
    if not message.author.bot:
        looked.append(message.id)


@client.event
async def on_ready():
    try:
        say("version", discord.__version__)
        guild = client.guilds[0]
        member = discord.utils.get([m async for m in guild.fetch_members(limit=None)], name="member")
        await channels(guild, member)
        await threads(guild, member)
        await invites(guild)
        await settings(guild)
        say("done")
    except Exception as error:
        say("error", "".join(traceback.format_exception(error)))


client.run(os.environ["TOKEN"])
