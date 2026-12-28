# A copy with the bot of the host

Whoever hosts slim-m for others can offer a move from Discord with a bot of their own, so that a customer makes no bot.
The token of that bot reads every server that added it, so it must not reach a Space.

- The host runs a gate that holds the token and speaks the few reads of Discord's API that a copy needs.
- `SLIMM_MOVE_GATE_URL` is the address of that API, `SLIMM_MOVE_GATE_KEY` the key this server is known by there.
- The importer is the same one. It signs in at the gate with the key in place of a token, and the gate answers for the one server that was proven for this Space.
- The owner of the Discord server signs in on the host's pages, which proves the server is theirs. No code is typed at Discord.
- Files come straight from Discord's file store, whose addresses are public.

## What the host asks

`/hosted/move` in `schema/openapi.yaml`, with the key as a bearer token.
Beginning again is safe: the same call begins a copy, goes on with a paused one, or only answers when it runs.
Nothing is copied before the owner of the Space has an account in it.

## Members who link Discord

Linking needs the secret of a Discord application, which a Space cannot be given either.
With `SLIMM_DISCORD_LINK_URL` the app sends a member to that page of the host instead, with the one-time word of the link added as `state`.
The host asks Discord who came and sends the browser back to `/links/discord/callback` with `who` (the account and the word, base64url JSON) and `proof` (HMAC-SHA256 of `who.<who>` with `SLIMM_MOVE_GATE_KEY`).
The key is of this Space alone, so nobody else can say who somebody is here, and a statement made for one link is good for no other.

## What is not copied

Not copied this way, because the bot asks for no right to it: private threads, bans, webhooks, automatic moderation, and channels the bot cannot see.

`files: newest` waits until all messages are here, fetches the newest files first, keeps a tenth of the room free and leaves out the rest.
The report says how many were left out, and a later copy with more room brings them.

Pausing and stopping only concern a copy of the host. One with a bot of the owner's own answers 409 and goes on.
The invite works for 30 days, as long as the one the app makes for the same text.
