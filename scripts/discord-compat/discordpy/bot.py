# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""An ordinary discord.py bot. Only the addresses differ from what one would write for Discord."""

import datetime
import io
import json
import os
import traceback

import discord
import yarl
from discord import app_commands
from discord.ext import commands
from discord.gateway import DiscordWebSocket

import layouts

API = os.environ["API"]
discord.http.Route.BASE = f"{API}/api/v10"
DiscordWebSocket.DEFAULT_GATEWAY = yarl.URL(API.replace("http", "ws", 1) + "/gateway/")


def say(step, value=True):
    print(json.dumps({"step": step, "value": value}), flush=True)


def failed(where, error):
    say("error", f"{where}: {''.join(traceback.format_exception(error))}")


class Play(discord.ui.View):
    @discord.ui.button(label="Play", style=discord.ButtonStyle.primary, custom_id="play")
    async def play(self, interaction, _button):
        await interaction.response.edit_message(content=f"Played by {interaction.user.name}", view=None)

    async def on_error(self, interaction, error, item):
        failed("view", error)


class Hello(Play):
    @discord.ui.select(custom_id="pick", options=[
        discord.SelectOption(label="Red", value="red"), discord.SelectOption(label="Blue", value="blue")])
    async def pick(self, interaction, select):
        await interaction.response.send_message(f"Picked {','.join(select.values)}")


class Report(discord.ui.Modal, title="Report"):
    what = discord.ui.TextInput(label="What", custom_id="what")

    async def on_submit(self, interaction):
        await interaction.response.send_message(f"Reported: {self.what.value}")

    async def on_error(self, interaction, error):
        failed("modal", error)


intents = discord.Intents.default()
intents.members = True
intents.message_content = True
bot = commands.Bot(command_prefix="!", intents=intents)


@bot.tree.command(description="Rolls dice")
@app_commands.rename(whose="for")
async def roll(it: discord.Interaction, sides: app_commands.Range[int, 2], whose: discord.Member | None = None):
    await it.response.send_message(f"{(whose or it.user).mention} rolled a {sides}-sided die")


@bot.tree.command(description="Shows your cards")
async def hand(it: discord.Interaction):
    await it.response.send_message("Your hand", view=Play(), ephemeral=True)


@bot.tree.command(description="Thinks first")
async def slow(it: discord.Interaction):
    await it.response.defer()
    await it.edit_original_response(content="Thought about it")
    await it.followup.send("And more")


@bot.tree.command(description="Opens a form")
async def report(it: discord.Interaction):
    await it.response.send_modal(Report())


@bot.tree.command(description="Shows a laid-out message")
async def panel(it: discord.Interaction):
    await it.response.send_message(view=layouts.Panel(), files=layouts.files())
    sent = await it.original_response()
    read = await it.channel.fetch_message(sent.id)
    say("panel", [one.type.value for one in read.components])


@bot.tree.command(description="Opens a form with every kind of field")
async def survey(it: discord.Interaction):
    await it.response.send_modal(layouts.Survey())


@bot.tree.command(description="Opens a form about places")
async def places(it: discord.Interaction):
    await it.response.send_modal(layouts.Places())


@bot.tree.command(description="Finds a city")
async def city(it: discord.Interaction, name: str | None = None):
    await it.response.send_message(f"City: {name}")


@city.autocomplete("name")
async def cities(_it, current: str):
    return [app_commands.Choice(name="Berlin", value=f"{current}rlin")]


@bot.tree.context_menu(name="Show name")
async def show_name(it: discord.Interaction, user: discord.Member):
    await it.response.send_message(f"That is {user.name}")


@bot.tree.error
async def on_tree_error(_it, error):
    failed("command", error)


@bot.command()
async def ping(ctx):
    await ctx.reply("pong")


@bot.command()
async def moderate(ctx):
    """What a moderation bot does all day, on the person who asked."""
    guild, member = ctx.guild, ctx.author
    role = await guild.create_role(name="Helper", colour=0xFF0000, reason="check")
    role = await role.edit(name="Helpers", hoist=True)
    await member.add_roles(role)
    await member.edit(nick="Mo")
    await member.timeout(datetime.timedelta(minutes=1), reason="too loud")
    await member.timeout(None)
    await member.remove_roles(role)
    say("role", {"name": role.name, "color": role.colour.value, "hoist": role.hoist})
    await role.delete()
    lines = [await ctx.send(text) for text in ("one", "two", "three")]
    await lines[0].add_reaction("\u2705")
    await lines[0].add_reaction("\u274c")
    await lines[0].clear_reactions()
    await lines[1].add_reaction("\u2705")
    await lines[1].clear_reaction("\u2705")
    await ctx.channel.delete_messages(lines)
    say("cleared", len(lines))
    say("bans", len([one async for one in guild.bans()]))
    log = guild.audit_logs(action=discord.AuditLogAction.member_update, limit=10)
    say("audit", [{"who": str(one.user.id), "whom": str(one.target.id), "why": one.reason} async for one in log])


@bot.command()
async def leave(ctx):
    await ctx.guild.leave()


@bot.event
async def on_command_error(_ctx, error):
    failed("text command", error)


@bot.event
async def on_raw_bulk_message_delete(event):
    say("bulk", len(event.message_ids))


@bot.event
async def on_raw_reaction_clear(_event):
    say("reactions gone")


@bot.event
async def on_raw_reaction_clear_emoji(event):
    say("emoji gone", event.emoji.name)


@bot.event
async def on_audit_log_entry_create(entry):
    say("logged", entry.action.value)


@bot.event
async def on_guild_remove(_guild):
    say("left")


async def start():
    guild = bot.guilds[0]
    say("version", discord.__version__)
    say("guild", {"name": guild.name, "owner": str(guild.owner_id), "me": str(bot.user.id)})
    bot.tree.copy_global_to(guild=guild)
    say("commands", len(await bot.tree.sync(guild=guild)))
    say("members", len([m async for m in guild.fetch_members(limit=None)]))
    channel = discord.utils.get(guild.text_channels, name="general")
    embed = discord.Embed(title="Ready", description="Up and running", colour=0x33AA55)
    hello = await channel.send(embed=embed, view=Hello(timeout=None))
    await hello.add_reaction("\u2705")
    await channel.send("a file", file=discord.File(io.BytesIO(b"one two"), "list.txt"))
    draft = await channel.send("draft")
    await draft.edit(content="final")
    await draft.pin()
    await draft.reply("and an answer")
    say("history", len([m async for m in channel.history(limit=10)]))
    say("pins", len([m async for m in channel.pins()]))
    gone = await channel.send("gone soon")
    await gone.delete()
    async with channel.typing():
        say("ready")


@bot.event
async def on_ready():
    try:
        await start()
    except Exception as error:
        failed("start", error)


@bot.event
async def on_message(message):
    if not message.author.bot:
        say("heard", message.content)
    await bot.process_commands(message)


@bot.event
async def on_raw_reaction_add(event):
    if event.user_id != bot.user.id:
        say("reaction", event.emoji.name)


@bot.event
async def on_resumed():
    say("resumed")


bot.run(os.environ["TOKEN"])
