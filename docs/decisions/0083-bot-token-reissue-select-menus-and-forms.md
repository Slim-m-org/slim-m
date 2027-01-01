# 0083 - Bot token re-issue, select menus and forms

Status: accepted, implemented
Date: 2026-10-20

## The ask

Two cards from the 2026-10-18 discovery review.
An administrator who lost a bot's token could only revoke the bot and make another, which orphans its messages, role and username.
Message components were buttons only, so every real input was typed prefix syntax and choosers faked a select with up to 25 buttons.

## Token re-issue

`POST /bots/{botId}/token` revokes the bot's live token and session and mints a new pair in one transaction, and returns the token once, in the same `NewBot` shape `createBot` uses.
It works on a bot whose token was already revoked, which is the lost-token case, and refuses a bot removed from the Space with a 409: a removed bot gets its token back with the member.
It is audited as `bot_token_reissue` in the moderation history, written in the same transaction.
No migration: 0118 already dropped the audit action CHECK.
0028 said the token does not rotate, and that still holds for the bot itself.
This is an administrator's act, not a rotation the bot performs, so a dropped response costs one more click rather than a dead bot.
The Bots screen gets a "Re-issue token" action behind a confirmation, and shows the result in the same one-time reveal with a row for the ".env" lines.

## Select menus

A component row holds up to five buttons, or one `select`.
A select has a `custom_id` (unique among the message's ids), an optional placeholder, 1 to 25 options (label, value, optional description) and `min_values` / `max_values`.
Choosing is the existing press route with `values`: `POST /channels/{c}/messages/{m}/interactions` takes `values` for a select and refuses them for a button.
The server checks each value is offered, none twice, within the bounds.
The bot hears `interaction.created` with kind `select` and the `values`; nothing about the choice is stored.
Values ride the event only, so the interaction row still holds no content.

## Forms

A bot answers a press by opening a form: `POST /channels/{c}/interactions/{i}/form` with a title and one to five text fields.
That counts as answering the press, and the presser alone receives `interaction.form`.
The form is kept on the press row (migration 0141, which also widens the `kind` CHECK) so the submission can be checked against it.
A press opens at most one form.
The member submits with `POST /channels/{c}/interactions/{i}/submit`, a new idempotent interaction of kind `form_submit`.
The server fills every field, rejects unknown keys, empty required fields, overlong text and invisible characters, and the bot receives `fields` and `origin_interaction_id`, the press the form was opened on.
A press accepts one submission, recorded in the same migration (`submitted_id`, `submitted_fields`) by a conditional write: the same id with the same answers is a retry, anything else gets 409.
A retry of answers that arrived does not reach the bot a second time, so the app offers one only while the server has not taken them; after that it says that they were sent and that the form has to be opened again.
Only the member the form was opened for may submit it, and only while the press is inside its 15 minutes.

## Choices and files in a form (2026-12-23)

A field has a `kind`: `select`, `radio`, `checkboxes`, `checkbox`, `people`, `roles`, `people_and_roles`, `channels` or `files` beside the text it was before.
A form holds up to 40 fields and texts between them, as Discord's does, and a text field up to 4000 characters.
All answers together are bounded too: 40000 typed characters, 250 chosen people, roles, channels and files, 50 of them files, and 256 KiB for the request.
What was chosen travels in `choices`, beside the texts in `fields`, so an older app and an older bot library read what they always read.

An app older than this draws a text field for each field.
The server therefore moves a bot's `placeholder` for the new kinds to `prompt` and says "Update the app to answer this" in its place, and refuses a text typed there with the same advice.
The alternative, an app that says what it can draw, would have refused the whole form where most of it can be filled in.

The server looks up every chosen person, role, channel and file.
What the person cannot see answers like what does not exist, and is left out of what the bot chose from the start before the form is shown.
A person somebody blocked can be chosen, since a refusal would tell who blocked whom.
A channel the person sees and the bot does not is refused with a reason of its own.

A file is an upload of the person's own, on no message.
The bot may fetch it for 15 minutes after the form was sent, while it is in the Space, sees the channel and has the sign-in it had then; the grant is in memory only and the file is deleted afterwards unless something else has it.
Through the Discord-compatible API the signed address alone is enough, because bot libraries fetch it without their token.
Its signature names the bot, the file and the end, it is given in that one submission only, and it is always a download that no cache keeps and no preview shows.
Files of a private answer still need the token.

## Client

A select that picks one of at most eight options is the anchored menu (desktop-vs-mobile rule 2, a sheet under 600 wide through `ContextMenuRegion`).
A longer list, or a multiple choice, is a `showAppSheet` task with an explicit Choose (rule 4).
The form is a `showAppSheet` (rule 4) opened from the shell by `BotFormGate`, wherever the member is.
The sheet waits for the bot to answer the submission and closes on `interaction.answered`, and says so inline after about five seconds of silence.

## Library

`slimbots` 0.17.0 adds `Select`, `SelectOption`, `Form`, `FormField`, `interaction.values`, `interaction.fields`, `interaction.open_form`, and `@bot.select` and `@bot.form`, which route like `@bot.button`.

## What this does not decide

- Text inputs on a message, or a form opened without a press.
- Persisting a half-filled form across a reload.
- Select menus of users, roles or channels on a message.
