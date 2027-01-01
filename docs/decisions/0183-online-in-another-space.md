<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0183 - Online in another Space

Status: accepted, 2026-12-30.
Refines what decision 0068 (several servers in one app) shows to the members of each Space.

## The ask

The owner asked for a status between online and offline: a sign that somebody is online, but has another of their Spaces in front of them.
Every signed-in Space keeps its own connection, so such a person was a plain green dot in all of them.

## What it shows

- A thin green ring where the dot would be, named "Online in another Space" on hover, for screen readers and on the profile card.
- It refines `online` and nothing else.
  Away, do not disturb and offline look as they did, and it draws over the phone glyph as they do.
- It never says which Space, not to an administrator either.
  The app sends only "not on screen here", so no server learns more than that.
- Everything that sorts or counts people who are online counts them as online.
- Nobody sees it about themselves: whoever reads the list is looking at this Space.

## On the wire

One additive boolean, `elsewhere`, beside values that did not change:

- The client says it in its `hello` and in its `viewing` report.
  It holds until the next report, so it costs one frame per switch and no refresh.
- The server says it in `presence.changed` and `GET /presence`, only beside `online`.

`status` stays `online`, so an older app, a bot and the Discord-compatible API see what they always saw.
A field on an existing frame rather than a frame of its own, because an older server ignores the field, and because the front of a sleeping hosted Space already keeps the last `viewing` without waking the Space for it.
That front keeps it for a minute only, as a list of open channels is worth nothing later, so a switch longer before the Space wakes is told with the next report.
A switch that had not been told when the Space went to sleep is told by the server that wakes.

## Who counts as elsewhere

A member, when every live connection of theirs says so.
One that says nothing (an older app, a REST heartbeat) counts as here, so a phone left open on this Space wins over a desktop that moved on.

## Privacy

Somebody who appears offline in the Space they are looking at is not announced in the others: the ring there would tell whoever is in both that they are around after all.
Until the app knows how the person appears, it says nothing.
A server announces the change only for somebody plainly `online` there, so a frame never hints at a hidden member.

## Quick switches

The server waits three seconds after the last report before it tells anybody, and `GET /presence` answers the settled state as well.
Whoever goes away and comes back within that time causes no frame at all.
Two hundred members switching to and fro three times cost each viewer two hundred frames, one per person.
The wait is the server's because it alone sees every device of a person.
