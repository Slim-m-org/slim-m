<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# The screens for moving a server

What the app shows, and the two things it expects from the server beyond the import routes.
The code is `client/packages/app/lib/src/features/move_server/`.

## Where it stands

- Space settings, Configuration, "Move from Discord".
  Only the owner of the Space sees it, although the routes let every administrator in.
  One pane whose cards follow the state of the copy: the bot, the owner's code, the channels, the progress, the report.
- The card of a person copied from Discord.
  It says that nobody is behind the account and how to claim it, and offers no message, call, note or moderation.
  Reporting and blocking stay, because the messages are there to read.
  Administrators can remove what the person wrote, and hand out a claim code.
- Account settings, Connections: linking Discord brings old messages, and "Claim an old account" takes a code.

`GET /discord-import` is asked every two seconds while a state can change by itself, and every ten after a failed answer.
A 404 there reads as "This server cannot copy from Discord yet".

## Claim codes

For somebody who cannot link their Discord account, or on a server without Discord sign-in.
An administrator vouches for the person, as with a password reset code.
The server does not have these routes yet; the app hides both ends until `capabilities` in `GET /version` holds `discord_claim_codes`.

| Route | Who | Body | Answer |
| --- | --- | --- | --- |
| `POST /discord-import/people/{user_id}/claim-code` | administrators, with their password | `{ "password" }` | `{ "code", "expires_at" }`; an earlier code stops working |
| `POST /me/discord-claim` | any member | `{ "code" }` | `{ "display_name", "messages", "held_back": ["role name"] }` |

What the server has to hold:

- A code works once, runs out, and is stored as a hash.
- A wrong, used or old code is a 404 with the same words, and tries are limited.
- Claiming does what linking the Discord account does, roles held back included.
- A person banned on Discord cannot be claimed this way either.

## Not there

- A channel that is still being filled does not say so.
  Members cannot ask how a copy stands, so the server would have to mark such a channel.
