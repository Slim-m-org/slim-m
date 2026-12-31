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

## A picture of its own for the call tile

Added 2026-12-30.
The owner's tile was filled by their banner, and they asked to give the tile something different from it.

- `call_tile` has a fourth word, `picture`, for a picture apart from the banner.
  `POST` and `DELETE /me/call-tile-picture` and `GET /users/{userId}/call-tile-picture` are the banner's routes again: same body and pixel limits, same rate classes, same rights, a gif taken as sent, the same `ProfileChanged` event, which is how a running call hears of a change.
  Whoever manages a bot sets the bot's through `/bots/{botId}/call-tile-picture`, recorded as `bot.call_tile_picture` and `bot.call_tile_picture_remove`.
- An upload also puts the picture on the tile, in the same write, so there is no moment with one and not the other.
  Removing it gives the banner back to a tile that stood on it, and leaves a colour or plain tile as it is.
  Choosing `picture` without having one is a 400.
  Under another choice the picture is kept.
- The bytes are `call-tile-<user id>` in the avatar directory, and `users.call_tile_picture_updated_at` (migration 0466) is their version.
  They go wherever a banner's do: the picture sweep, sealing, the backup and its drill, a member's own export (`profile/call-tile`), the deletion of an account.
- The database does not hold the word.
  `users.call_tile` has a CHECK for three words, and SQLite can only widen one by rebuilding `users`, the table nearly every other one points at.
  Migration 0466 adds `call_tile_picture_chosen` instead: a tile is a picture when that is 1, there is a picture and `call_tile` is `banner` or unset.
  Two added columns cannot damage a row.
  They are no way back: a server from before a migration does not start on the newer database, so going back means restoring the backup (`deploy/README.md`).
- A picture kept under another choice is its owner's alone, which a banner is not, being on the card all along.
  Everybody else is told `call_tile_picture_updated_at: null` and gets a 404 from the fetch, until the tile stands on it again.
  Whoever manages a bot learns of the bot's put-away picture from `GET /bots`, to replace or remove it.
- An older app reads the unknown word as `banner`, as the schema has always said.
  An older server sends no `call_tile_picture_updated_at` on `Me`, and the app then does not offer the choice.
- The picture is cropped to 8:5 (1280 by 800), the shape of a tile in a call of people only.
  Tiles from 4:5 (people stacked beside a share) to about 11:5 (a wide stage or a phone's strip) are common, so the frame dims what those may cut off: a strip on every side.
  At 4:5 only the middle half of the width shows.
  The frame also marks where the avatar and the name lie over the picture.
  One long tile on a phone cuts more of the top and bottom.
- A gif shows its first frame, and words stand on the same pill, for the reasons above.
- The tile a canvas gives somebody is only there while their camera or share is on, so no ground is ever seen on it.

## Not decided here

Per-space banners, banner moderation beyond the existing reporting and removal of an account, and a size beyond the avatar cap.
