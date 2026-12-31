<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0176 - A role can have any colour

Status: accepted, 2026-12-30.
Changes the line about role colours in [0151](0151-discord-compatible-api.md).

## The question

A role had one of ten colours, chosen so that a name in it reads on every theme.
Roles copied from Discord got the nearest one, so two similar roles looked the same.
The owner asked why roles have no full colour picker.

## Decision

- A role can have any colour. It is stored exactly, as `roles.color_rgb` (0xRRGGBB).
- A copied role has the colour it had on Discord, and a bot gets back the colour it set.
- Being readable is the screen's work. A name whose colour has too little contrast on the reader's own theme is drawn lighter or darker, only as far as 4.5 to 1 needs. That counts for every row a name lies on: a mention, a hovered or ticked row, and a pane over a picture. The name keeps one colour while its row is hovered. Nobody is told that a colour is not allowed, and what is stored never changes.
- Lighter and darker mean mixed with white or black. A pale role stays pale and a dark one dull, so two roles that differ still do. Moving only the lightness made pale pink as vivid as red.
- The role page shows one row, Colour, which opens the picker. The ten colours are no longer offered beside it (changed 2026-12-30, at the owner's request). None and Neutral stay as choices inside the picker: Neutral keeps the colour of ordinary text and stops the search for a colour at that role, which white or grey does not say. A server that knows only the ten gets their swatches in the picker's place.
- One picker serves roles, the profile, themes and the canvas. It offers the last three colours picked anywhere on this device, and only a colour kept with Done counts. It is opened through one app helper, which a test enforces.
- On the wire the exact colour is a new field beside the index: `color_rgb` on a role, in `role.changed` and on `copied_roles`, and `role_colors_rgb` on profiles. The index stays the nearest one, so an older app shows what it showed before.
- Whoever sends an index, or null, without an exact colour takes the exact one away. That is what an older app does, and the last choice wins.
- Copied roles got an index from older servers. They get their exact colour once, at the first start, from what was kept of Discord. A role whose index is not the one the copy would have given was changed by somebody and stays.

## Not chosen

- **Refusing colours that are hard to read.** Themes differ from person to person, so there is no such list.
- **Sending a hex text in the old field.** Older apps read a number there.
- **Gradients and role icons.** Nobody asked for them.

## Consequences

- An older app shows white, grey and black roles in the colour of the next lower role, or none, because it does not know the neutral index.
- A small dot beside a role is moved less far than a name (2 to 1 on the rows it lies on), so that it stays close to the real colour.
- White and a middle grey end as the same grey where neither can be read, as do black and a very dark grey on a dark theme.
