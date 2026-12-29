<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0074 - Profile banner image

Status: accepted
Date: 2026-10-18

## The ask

The owner asked for an image instead of a colour banner on profiles, and chose "like avatars": anyone can upload a static image or a GIF for their own banner, through the same upload path, limits and media handling as avatars.

## Rule

A profile has an optional banner image.
Unset, the card draws the profile colour in the same band, so nothing changes for anyone who never uploads one.
Removing it returns to the colour.

## How it works

- `users.banner_updated_at` (migration 0137) is the only column.
  It is a cache-busting version, as `avatar_updated_at` is; the bytes live in the avatar directory under `banner-<user id>`, a name no UUID has.
- `POST` and `DELETE /me/banner`, `GET /users/{userId}/banner`, mirroring the avatar routes: same 2 MB body cap, same 4096 pixel and 40 MP limits, same rate classes, same `ProfileChanged` event so other clients refetch.
- Unlike an avatar, a GIF is accepted.
  The server stores the file as sent; nothing re-encodes it.
- `banner_updated_at` rides on `UserProfile` and `Me`.
  Account deletion removes the file.
- The client crops a still to 3:1 and shrinks it to fit before upload; a GIF goes up as picked, and is cover-cropped when drawn.
  Since 0.172 the band draws the middle of the picture; it was 4.5:1 then and is 4:1 since the owner asked for more overlap with the avatar (2026-12-29), whose lower half now hangs below it.
  The upload stays 3:1, because older apps draw all of it, and the crop frame dims the strips the card leaves out.
  The band sits above the member card header and in the "How others see you" preview.
  A GIF holds still while the window is unfocused or covered, through `AnimationGate`.

## The ring and the call tile

Added 2026-12-29.
The profile colour drew a ring on the card that nobody could switch off, and filled the whole call tile at full strength, chosen or not.
The owner asked for a way to switch the ring off, and for the call tile to follow the banner or a colour of its own.

- `profile_ring` switches the ring on the card.
  The ring that means "in a call with you" is not this one and always shows.
- `call_tile` is what a member's tile stands on, seen by everybody in the call: `banner`, `color` or `plain`.
  `banner` is the picture, or without one the soft wash the card's band has.
  `color` is `call_tile_rgb` at full strength, or the profile colour while that is null.
- Both start as the default for everybody, also for people who had picked a strong colour: ring on, tile `banner`.
  The columns (migration 0446) are null until somebody chooses, so a later change of the default reaches everyone who never did.
  The API always sends the resolved value.
- A profile without the fields comes from an older server and draws as before: ring on, tile in the full colour.
  The two settings rows stay hidden there.
- Text on a picture stands on the pill camera names use, dense enough for 4.5 to 1 over any picture in the built-in themes.
  The wash is held back only where the name would not reach that.
  Somebody connecting or reconnecting has a dimmed face and dimmed badges, but the pills stay whole: a dimmed pill lets the picture through its words.
- An upright camera keeps the profile colour in its side bars, and so does everything else the colour marks: initials, the card's band, the glow behind a call, the canvas cursor.
- A gif banner plays on the card and shows its first frame on a call tile.
  Twelve moving tiles used 22 to 29 % of a desktop core and redrew the call many times a second, against 1 to 4 % for still pictures.

## Not decided here

Per-space banners, banner moderation beyond the existing reporting and removal of an account, and a size beyond the avatar cap.
