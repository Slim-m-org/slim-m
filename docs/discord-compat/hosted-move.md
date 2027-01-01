# A copy with the bot of the host

Whoever hosts slim-m for others can offer a move from Discord with a bot of their own, so that a customer makes no bot.
The token of that bot reads every server that added it, so it must not reach a Space.

- The host runs a gate that holds the token and speaks the few reads of Discord's API that a copy needs.
- `SLIMM_MOVE_GATE_URL` is the address of that API, `SLIMM_MOVE_GATE_KEY` the key this server is known by there.
- The importer is the same one. It signs in at the gate with the key in place of a token, and the gate answers for the one server that was proven for this Space.
- The owner of the Discord server signs in on the host's pages, which proves the server is theirs. No code is typed at Discord.
- Files come straight from Discord's file store, whose addresses are public.
- Links to files that people pasted into messages have run out. The importer asks for new addresses with the one request that is no read: `POST /attachments/refresh-urls`, up to 50 addresses under `attachment_urls`, all of them `https://cdn.discordapp.com/attachments/...` or `/ephemeral-attachments/...`. A gate that answers 403 or 404, fails, or says nothing for five minutes is not asked again in the same copy, and the copy goes on. Then only those files come that Discord shows on the message itself. The others keep their link, the report names them, and a later copy tries them again.

## What the host asks

`/hosted/move` in `schema/openapi.yaml`, with the key as a bearer token.
Beginning again is safe: the same call begins a copy, goes on with a paused one, or only answers when it runs.
Nothing is copied before the owner of the Space has an account in it.

Two facts in the answer say whether anybody uses the Space besides its owner and the copy:

- `others_ever` counts the accounts ever made besides the owner's. Whoever waits, was removed or left counts; bots, webhooks and copied people do not.
- `is_written_in` is true once anybody wrote something that neither the copy nor the server wrote. The owner counts here. When it cannot be told any more who wrote a message, it says true.

Both are absent on older servers, which is not the same as nobody.
They are cheap in a Space with hundreds of thousands of copied messages, because authors are looked up and not messages.

## The line

With `SLIMM_HOST_LINE_URL` the app does all of it, and the owner of the Space needs no account with the host.
The app asks this server (`/host` in `schema/openapi.yaml`), and this server asks the host.

- Both sides make two words from the data key of the Space: HKDF-SHA256 without salt, 32 bytes, base64url without `=`.
- `slimm host line v1: from space` is what this server shows, as a bearer token.
- `slimm host line v1: from host` is what the host shows, in the header `Slimm-Host`. The host's calls use a key of their own, so `SLIMM_MOVE_GATE_KEY` alone opens nothing here.
- Each request is a `POST` with JSON to an address below `SLIMM_HOST_LINE_URL` and names the owner of the Space.

| Address | More in the body | Answer |
|---|---|---|
| `/state` | | how things stand |
| `/page` | `name` | an address that opens once |
| `/trip` | `for` (`bring`, `way_back`, `post`), `text`; for the sync `for` = `sync`, `guild`, `name` | an address that opens once |
| `/sync` | `act` (`ask`, `go_on`, `pause`, `end`, `drop`), `guild`, `name` | how things stand |
| `/server` | `guild` | how things stand |
| `/let-go` | | how things stand |
| `/ask` | `is_on`, `name` | how things stand |
| `/start` | `files` (`all`, `newest`, `none`), `optimize_files` (only when true) | how things stand |
| `/me` | `is_me` | how things stand, and `person`: who it was at Discord |
| `/look` | | how things stand |
| `/forget` | | how things stand |

How things stand is the schema `Host` without `reset` and `is_away`.
A host that reads `optimize_files` says `can_optimize_files: true` in `move` when this Space told it that it knows the word; the app offers the choice only then, so an older host, server or app keeps every file as it was sent.
A host that keeps a copied server in step adds `sync` ([link.md](link.md)): `is_offered`, `state` (`none`, `asked`, `refused`, `on`, `held`, `ended`), `why`, and `ask` with `url` and `until`.
A refusal is a 409 with a `code`, which the app gets as it is.
`person` goes no further than this server, which links that account to the owner.
`crates/slimm-server/tests/fixtures/host_line.json` has an example of each state and a pair of words to test against.

`scripts/pretend-host.py` plays the host beside a dev server, with the made-up key and states of `crates/slimm-server/tests/fixtures/host_line.json`.

## A new password for the owner

`SLIMM_HOST_RESET_URL` is the page of the host where an owner shows who they are after losing their password.
The host then asks `/hosted/owner-reset`, and answers with the reset code it gets.
While a device of the owner is in use, they are asked first: a no stops it for seven days, and without an answer it goes on after a day.
The code is an ordinary one, so it signs out every device and leaves the second step on.
`/hosted/second-step-off` turns that off.
Both are for the owner alone and stand in the moderation history.

## What the app asks the host

Only the host knows which server was chosen, whether its bot is still in there, and how far messages and files are together.
So this server asks the gate at `GET /hosted/move` with its key, and `GET /discord-import` passes the answer to the owner as `host_move`.

- `page` is where the owner goes on, and is null with `SLIMM_HOST_LINE_URL`, where the app does it all itself. Otherwise the app leads there from "Next steps" and from "Import a server", first with the host's bot and only then with a bot of their own.
- `percent` replaces the app's own number, so that the host's page and the app say the same. While the host does not answer, the last number stands.
- `trouble` says what the owner has to put right at Discord, or why the copy ended.
- `bot_left_at` is known once Discord confirmed it. The app asks for it every 20 seconds until then, for ten minutes at most.

It is asked when the app asks, at most every five seconds, and once after each change of a copy here.
A host that does not answer costs the page two seconds, and its last answer counts for a minute.
The field is null without a host, so a server of one's own shows nothing of it.

## Members who link Discord

Linking needs the secret of a Discord application, which a Space cannot be given either.
With `SLIMM_DISCORD_LINK_URL` the app sends a member to that page of the host instead, with the one-time word of the link added as `state`.
The host asks Discord who came and sends the browser back to `/links/discord/callback` with `who` (the account and the word, base64url JSON) and `proof` (HMAC-SHA256 of `who.<who>` with `SLIMM_MOVE_GATE_KEY`).
On the line the proof is `host_proof` instead, made with the word of the host, and no other counts.
The key is of this Space alone, so nobody else can say who somebody is here, and a statement made for one link is good for no other.

## What is not copied

Not copied this way, because the bot asks for no right to it: private threads, bans, webhooks, automatic moderation, and channels the bot cannot see.

`files: newest` waits until all messages are here, fetches the newest files first, keeps a tenth of the room free and leaves out the rest.
How large a linked file or a gif is nobody says before it is asked for: one that does not fit is left out before it is fetched, and smaller ones still come.
The report says how many were left out, and a later copy with more room brings them.

`optimize_files: true` compresses pictures and does not keep what was sent ([decision 0180](../decisions/0180-original-or-optimized-files.md)).
`GET /hosted/move` says `can_optimize_files: true` when this server knows that; an older one ignores the word, so a host offers the choice only then.

The answer names channels in `now` and `recent` only while the copy is one of the host's; with a bot of the owner's own the names stay out.
The host shows them to nobody but the owner of the Space.

`bot_of_host` in `GET /discord-import` tells the app that the bot was the host's, also after the copy has ended.

Pausing and stopping only concern a copy of the host. One with a bot of the owner's own answers 409 and goes on.
The invite works for 30 days, as long as the one the app makes for the same text.
