<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0173 - Raised hands, a soundboard switch, and one question about what a Space is for

Status: accepted, 2026-12-29.
Adds a Space-wide switch to the soundboard of decision 0118, and one page to the first minutes of decision 0161.

## The ask

The owner asked that some workplaces be able to do without the soundboard, and that calls get a raised hand.
Background blur was offered beside them and not picked.

## Raised hand

### What it is

A hand is an ask to speak, with an order everybody sees the same.
It is a LiveKit participant attribute, `hand_raised_at`, holding the server's time in milliseconds.
Only the server sets it, so nobody can claim an earlier place.
Clients sort by that time and then by identity, and somebody who joins later reads the same attributes from the room.

It is never stored: no table, no history, no audit entry, no notification to anybody outside the call.

### Keeping a place

- Lowering a hand and leaving the call give the place up.
- A dropped connection keeps it for 60 seconds after the server last heard from that person.
  The app raises the hand again when it is back, and the server answers with the old time.
- A hand that somebody else lowers while its owner is connected stays down.
  Lowered while the owner's connection is away, it comes back up at the end of the line, because the app cannot tell a lowered hand from a room that forgot it.
- The kept places live in the server's memory.
  A server restart keeps every hand the room still shows, because the room holds them, and loses only the place of somebody who is away at that moment.
- When the media server restarts, everybody comes back at once, each app raises its hand again and the kept times put them in the old order.

### Who may do what

- Anybody in the call may raise a hand, also somebody who may not speak.
  A member on a timeout may not.
- Whoever may silence others in the channel (`KICK_MEMBERS`) may lower one hand or all.
  Rank is not looked at, because lowering a hand takes nothing from its owner.
- There are no hands in a direct message between two people or in the AFK channel.
  A private group has them, and so does a channel with only two people in it.
- Raising has its own rate limit: three at once, then one every two seconds.

### Lowering itself

About ten seconds of its owner's own speech answer a hand.
A pause of up to two seconds counts as the same speech.
The call then says "Lowering your hand." with a "Keep it up" button, and the hand goes down five seconds later.
Kept up once, it stays until somebody lowers it.
The app decides this from what the media server already reports about who speaks; the server hears nothing new.

### Where it shows

- A badge with the place in the order on the tile, a hand in the voice channel's row, and a count that opens the list in order.
- A line in the call when somebody else raises a hand, for four seconds, also in full screen, in the popped-out window and in the header strip.
  Screen readers hear it.
  It makes no sound, so there is nothing to mute.
- The small player and the floating window show that line and no list.
- Over a board, the tiles carry the badge, and your own "Keep it up" shows there too.
- On a narrow window the button moves into the More menu when the bar is full.
- It is on the person's own "Show in dock" list like every other optional control, and on at first.
  Taken out, it is a row in More, and it stands in the bar only while that person's hand is up.
  Beside a canvas's tools it has a pin of its own, off at first, because the pan tool there is the same picture.
- While that person's hand is up, the button goes before the other pinned controls and before the carets.
  Those are in More, or under a long press, until the hand is down.
  It never takes the camera's place, so on a phone narrower than about 410 points it is still the first row of More.
- The shortcut is Ctrl+Shift+Y (Command on a Mac), with the other call shortcuts and under their switch.

A raise that fails says so in the call until it is closed.

### Encrypted calls

The hand is not part of what a call encrypts (decision 0171).
The server sets it, so the server and the media server know who raised a hand and when, as they know who is in the call and who is muted.

### Older versions

The server lists `raised_hands` among its capabilities, and the app shows nothing of hands without it.
An older app in a newer call shows no hands and is otherwise unchanged.

## Switching hands off

Some Spaces have no use for them, so the owner asked for a switch.
`raised_hands_enabled` is a Space setting under Calls, on for every existing and new Space.
Off means:

- The button, the menu row, the shortcut, its row in the shortcut list and the list of hands are gone, for admins as well.
- The server refuses every raise with `403 raised_hands_off` and a sentence, for bots too.
  Lowering is never refused.
- Hands that are up go down in every running call at once.
  The change is answered after two seconds at most, and a media server slower than that is worked through afterwards.
  A hand it refuses to lower is tried once more and keeps neither the others up nor people outside the call from hearing of them.
  A raise that crosses the change is lowered again by the request that made it.
  A media server that cannot be reached keeps neither the setting nor the other calls from changing.
- After a restart the server knows a call only from its first heartbeat, so a hand it missed goes down with that.
- `/version` carries the setting and leaves `raised_hands` out of its capabilities, so an app from before the switch stops offering the hand as well.
- The app shows no switch on a server that does not know it, and keeps hands as they are there.

## Soundboard switch

`soundboard_enabled` is a Space setting under Calls, on for every existing and new Space.
It stood above the clips until 2026-12-30; while it is off, a line there says so and leads to Calls.
Off means:

- The button is gone from calls, for admins as well.
- The server refuses every play with `403 soundboard_off` and a sentence.
  Bots get the same, and the Discord-compatible side answers in its own error shape with that sentence.
- The clips and their management stay, and so do `USE_SOUNDBOARD` and each listener's own switch.
- Open apps follow at once, since the setting is part of `/version` and a change to it is announced like the Space's name.

## What is this Space for?

The owner of a new Space is asked once, during setup: friends or work.
The answer is not stored and there is no such row in the settings.
It only sets starting values, which are listed in one place, `client/packages/app/lib/src/space_starting_values.dart`:

| Answer | What it sets |
| --- | --- |
| Friends | nothing |
| Work | the soundboard off |
| Skip | nothing |

It is asked only while the owner is alone in the Space and only by a server that has something to set.

## Left out

- Background blur.
- A sound for a raised hand.
- Hands in the call history, in transcripts or for bots.
- Stronger noise suppression as a starting value for work.
