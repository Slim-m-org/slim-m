<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# The screens for moving a server

What the app shows, and the two things it expects from the server beyond the import routes.
The code is `client/packages/app/lib/src/features/move_server/`.

## Where it stands

- "Import a server": under "Next steps" while the owner is the only person in the Space.
- Where the Space is hosted and `host_move` says that a server is still to be brought, "Next steps" begins with it and leads to the host's page (`providers/host_move.dart`).
  "Import a server" then offers the host's bot first, and the steps for another way only when asked for.
  What the owner has to put right at Discord stands in the place of the time, with a button to that page.
- Space settings, Import and export has its row for the owner at any time, and says "Copied server" once a copy exists.
  Only the owner of the Space sees it, and the routes let nobody else in, apart from handing out a claim code and removing what a person wrote.
  One page whose cards follow the state of the copy: the bot, the owner's code, the channels, the progress, the report.
  Names and the removal are about `copied`, the server something is here of, which the newest copy need not be about.
  Each channel in `gone` is asked about: delete the copy, or keep it.
  A copy of a server that is here already compares all messages or, for speed, the recent ones only, and its bar counts what it compared.
- The card of a person copied from Discord.
  It says that nobody is behind the account and how to claim it, and offers no message, call, note or moderation.
  Reporting and blocking stay, because the messages are there to read.
  Administrators can remove what the person wrote, and hand out a claim code.
- Account settings, Connections: linking Discord brings old messages, "This was me" asks an administrator, and "I have a code" takes a code.
  The app names them in this order everywhere, the one that needs nobody first (`ClaimWay`).
  The rows for Discord and Slack are there only where somebody from there can be claimed, the member was claimed, or an account is linked already.
- The page about old messages, which a new member sees once ([onboarding.md](../design/onboarding.md#old-messages)).
- Space settings, Joining and invites: the requests that wait, for administrators.

## While it copies

One bar for the whole, and under it the steps Channels and people, Messages, Files and Check, worked out from `phase` and the counts in `providers/move_server_steps.dart`.
The bar never goes back while somebody looks, because going on after a pause repeats the first steps quickly.
With the bot of a host the bar, the line above the channels and the host's page show the same number, `host_move.percent`.
The time left is shown during Messages only: `seconds_left` counts nothing else, so with files it says "left for the messages".
`progress.waiting_for` puts one line under the bar, that Discord does not answer or asks for a rest.

Nobody watches for hours, so the page says that it can be closed.
The owner hears of the end, and of a pause, stop or failure they did not cause here, from a line above the app and from a push.
The line stays until it was opened or dismissed on this device, and a week at most (`providers/move_server_news.dart`).

## When it is done

First comes "Your server is here": the invite to paste on Discord with a link for 30 days, and what to do next.
Then how people claim their messages, then the report.
What still asks for the owner follows: roles held back, channels gone on Discord, and whether copied names show.
The steps to another copy are folded under "Copy again", so a finished page does not look unfinished; after a failed or cancelled copy they stand open.

Somebody who joins reads in the first step of the welcome that their old messages can be theirs, while copied people without an account are here.

## How it asks

`GET /discord-import` is asked every two seconds while a state can change by itself, and every ten after a failed answer.
A 404 there reads as "This server cannot copy from Discord yet", unless a copy went on a moment ago: then it is a failed answer.

## "This was me"

The app hides it until `capabilities` holds `claim_requests` ([decision 0165](../decisions/0165-this-was-me.md)).

| Route | Who | Does |
| --- | --- | --- |
| `GET /me/claim-request` | any member | their one request, waiting or answered |
| `POST /me/claim-request` | any member | asks for a copied person |
| `DELETE /me/claim-request` | any member | takes it back, or puts the answer away |
| `GET /claim-requests` | administrators | the copied people asked for, each with the first members who ask |
| `GET /claim-requests/people/{id}` | administrators | the rest of the members who ask for one person |
| `POST /claim-requests/{id}/answer` | administrators | yes or no |

`needs` on a request says what a yes takes when it is the administrator's own: their password, or another administrator.

## Claim codes

The owner approved them on 2026-12-22; this section is the contract the server's routes are built to.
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

- It works once, for three days, and is stored as a hash.
  It has 125 random bits, and an account has eight tries and then one every five minutes, so it is not guessed in that time.
  The sheet says the end as a weekday.
- It dies when the person links Discord, when what they wrote is erased, and when the copy is removed.
- A wrong, used or old code is a 404 with the same words, and tries are limited for both routes together.
- Handing out and claiming are both in the audit log, without the code.

## A channel that is still being filled

The channel says that its history is still being copied, to everybody who sees it.
The app asks `GET /channels/{channelId}/history-copy`; see [import-screens.md](import-screens.md).
