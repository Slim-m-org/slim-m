<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# The screens for moving a server

What the app shows, and the two things it expects from the server beyond the import routes.
The code is `client/packages/app/lib/src/features/move_server/`.

## Where it stands

- Space settings, Configuration, "Move from Discord".
  Only the owner of the Space sees it, although the routes let every administrator in.
  One pane whose cards follow the state of the copy: the bot, the owner's code, the channels, the progress, the report.
  Names and the removal are about `copied`, the server something is here of, which the newest copy need not be about.
  Each channel in `gone` is asked about: delete the copy, or keep it.
- The card of a person copied from Discord.
  It says that nobody is behind the account and how to claim it, and offers no message, call, note or moderation.
  Reporting and blocking stay, because the messages are there to read.
  Administrators can remove what the person wrote, and hand out a claim code.
- Account settings, Connections: linking Discord brings old messages, and "Claim an old account" takes a code.

`GET /discord-import` is asked every two seconds while a state can change by itself, and every ten after a failed answer.
A 404 there reads as "This server cannot copy from Discord yet", unless a copy went on a moment ago: then it is a failed answer.

## Claim codes

A proposal: whether they exist at all is the owner's open decision, and the server has no routes for them.
The app hides both ends until `capabilities` in `GET /version` holds `discord_claim_codes`.

They are for somebody who cannot link their Discord account, or for a server without Discord sign-in.
An administrator vouches for the person, as with a password reset code.

| Route | Who | Body | Answer |
| --- | --- | --- | --- |
| `POST /discord-import/people/{user_id}/claim-code` | administrators | `{ "password" }` | `{ "code", "expires_at" }`; an earlier code stops working |
| `POST /me/discord-claim/preview` | any member | `{ "code" }` | `{ "user_id", "display_name", "messages", "avatar_updated_at" }`; uses nothing up |
| `POST /me/discord-claim` | any member | `{ "code" }` | `{ "display_name", "messages", "held_back": ["role name"] }` |

Handing out a code:

- It needs the administrator's password, and a rank above every role the copied person would get.
- It is refused for bots, webhooks, people banned on Discord or here, and accounts somebody claimed already.

Claiming with one:

- It is refused for bots, trial accounts, and people linked to another Discord account.
  The refusal is a 403 or 409 whose `error` the app shows as it is.
- It does what linking the Discord account does, roles held back included.
- It cannot be undone, so the app shows the name and picture first and then asks.

The code itself:

- It works once, runs out after a short time, and is stored as a hash.
- It dies when the person links Discord, when what they wrote is erased, and when the copy is removed.
- A wrong, used or old code is a 404 with the same words, and tries are limited for both routes together.
- Handing out and claiming are both in the audit log, without the code.

## Not there

- A channel that is still being filled does not say so.
  Members cannot ask how a copy stands, so the server would have to mark such a channel.
