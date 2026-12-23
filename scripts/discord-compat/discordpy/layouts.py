# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Messages laid out with the newer components, and a form with every kind of field."""

import io
import struct
import zlib

import discord
from discord import ui


def picture(width, height, colour):
    """A plain coloured picture, so that nothing has to be fetched."""
    def chunk(name, data):
        return struct.pack(">I", len(data)) + name + data + struct.pack(">I", zlib.crc32(name + data))
    rows = (b"\0" + bytes(colour) * width) * height
    head = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", head) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def files():
    made = {
        "cover.png": picture(160, 160, (80, 110, 200)), "one.png": picture(240, 160, (200, 90, 90)),
        "two.png": picture(160, 240, (90, 170, 110)), "list.txt": b"a b c"}
    return [discord.File(io.BytesIO(data), name) for name, data in made.items()]


class Next(ui.Button):
    def __init__(self):
        super().__init__(label="Next", style=discord.ButtonStyle.success, custom_id="next")

    async def callback(self, interaction):
        self.view.round.content = f"Round 2, by {interaction.user.name}"
        await interaction.response.edit_message(view=self.view)


class Panel(ui.LayoutView):
    def __init__(self):
        super().__init__(timeout=None)
        self.round = ui.TextDisplay("Round 1")
        speed = ui.Select(custom_id="speed", options=[
            discord.SelectOption(label="Slow", value="slow"), discord.SelectOption(label="Fast", value="fast")])
        self.add_item(ui.TextDisplay("# Tonight\nEverything in **one** message"))
        self.add_item(ui.Container(
            ui.Section(ui.TextDisplay("### Now playing"), self.round,
                       accessory=ui.Thumbnail("attachment://cover.png", description="The cover")),
            ui.Separator(spacing=discord.SeparatorSpacing.large),
            ui.Section(ui.TextDisplay("Take the next round"), accessory=Next()),
            ui.ActionRow(ui.Button(label="Stop", style=discord.ButtonStyle.danger, custom_id="stop"),
                         ui.Button(label="Rules", url="https://example.com/rules")),
            ui.ActionRow(speed), accent_colour=0xE08A3C))
        self.add_item(ui.MediaGallery(
            discord.MediaGalleryItem("attachment://one.png", description="Red"),
            discord.MediaGalleryItem("attachment://two.png", description="Green", spoiler=True)))
        self.add_item(ui.File("attachment://list.txt"))


class Survey(ui.Modal, title="Survey"):
    hint = ui.TextDisplay("Takes **a minute**.")
    why = ui.Label(text="Why", component=ui.TextInput(custom_id="why"))
    days = ui.Label(text="Days", description="One or two", component=ui.Select(
        custom_id="days", min_values=1, max_values=2, options=[
            discord.SelectOption(label="Monday", value="mon", description="Evening"),
            discord.SelectOption(label="Friday", value="fri"), discord.SelectOption(label="Sunday", value="sun")]))
    company = ui.Label(text="With", component=ui.UserSelect(custom_id="with", required=False, max_values=3))
    size = ui.Label(text="Size", component=ui.RadioGroup(custom_id="size", options=[
        discord.RadioGroupOption(label="Small", value="s"), discord.RadioGroupOption(label="Large", value="l")]))
    sure = ui.Label(text="Sure", description="No way back", component=ui.Checkbox(custom_id="sure"))

    async def on_submit(self, interaction):
        people = ",".join(one.name for one in self.company.component.values)
        await interaction.response.send_message(
            f"Survey: {self.why.component.value} {','.join(self.days.component.values)} {people} "
            f"{self.size.component.value} {str(self.sure.component.value).lower()}")


class Places(ui.Modal, title="Places"):
    where = ui.Label(text="Where", component=ui.ChannelSelect(custom_id="where"))
    extras = ui.Label(text="Extras", component=ui.CheckboxGroup(custom_id="extras", options=[
        discord.CheckboxGroupOption(label="Music", value="music"),
        discord.CheckboxGroupOption(label="Food", value="food", default=True)]))

    async def on_submit(self, interaction):
        where = self.where.component.values[0].name
        await interaction.response.send_message(f"Places: {where} {','.join(self.extras.component.values)}")
