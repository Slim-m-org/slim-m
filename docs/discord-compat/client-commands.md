# Commands from Discord-style bots, in the client

What the server offers today, and what a client should send once it has a form for command options.

## Today

A bot that registers commands through the Discord-compatible API needs nothing from the client.

- `GET /channels/{id}/bot-commands` lists its typed commands under the prefix `/`, so the composer completes them.
  Five options at most are listed, choices only when each is one word, and a command with subcommands shows them as the choices of its first option.
- A message that starts with `/` and such a name is taken as that command.
  The bot gets an interaction, the text is not stored, and nobody else learns that anything was sent.
  The answer to the send has `deleted` set, and the author's other devices get `message.deleted`, so every client drops its own copy.
- Options are read in their registered order, separated by spaces, with quotes around a value of several words.
  The last text option takes the rest of the line.
  `name:value` works too, for an option out of order.
- People are written `@name`, roles `@[Role name]` or `@name`, channels as the composer inserts them or `#name`.
- A wrong or missing option is a 400 whose text names the option, and nothing is sent.
  A command whose bot is not connected is a 409 that names the bot.
  Both carry the code `command_refused`; the client then puts the text back into the composer and shows the reason there.
- Two bots may have one name: the one that has had it longer answers to `/name`, the other to `/name@bot`.
- A native bot that registered the same name under `/` keeps getting plain text.

## Structured commands

The app's own way, used wherever `GET /channels/{id}/app-commands` answers; a server without the route leaves typed commands as they are.
The code is `client/packages/app/lib/src/features/app_commands/`.

1. The composer lists every command of every bot, at most 50 rows, with its bot and description.
   Entries of kind `message` stand in the menu of a message and those of kind `user` on a person's card, eight at most, under the bot's name.
2. A command with options opens a form (`showAppSheet`, rule 4), one field per option by `type`, with `choices`, `min_value`, `max_value`, `min_length` and `max_length` applied while typing.
   A command with subcommands shows them first; the chosen one wraps the values, up to two levels deep.
   A command that asks for nothing is completed in the composer and runs when it is sent, without becoming a message.
   `/name` followed by answers is still sent as text, so a line somebody knows by heart keeps working.
3. An option with `autocomplete` calls `POST .../app-commands/{commandId}/suggestions` with the options so far and `focused` on the open one, after a short pause in typing.
   The answer takes up to 3 seconds and may be empty; what was typed counts then.
4. `POST .../app-commands/{commandId}/run` runs it.
   People, channels and roles go by their slim-m id; the server turns them into the numbers a bot knows.
   `interaction.answered`, `interaction.form` and a private message name the `id` of the run; above the composer a line waits for the first of them for 5 seconds.
   A refusal stays in the form with what was typed, or above the composer with a retry where there was no form.
5. Options of type 11 (a file) are refused for now: a command cannot carry a file yet.
   The form says so, and does not run where the file is required.

```json
{
  "id": "0193f0c0-0000-7000-8000-000000000001",
  "options": [
    { "name": "give", "type": 1, "options": [
      { "name": "to", "type": 6, "value": "0193f0c0-0000-7000-8000-000000000002" },
      { "name": "amount", "type": 4, "value": 3 }
    ] }
  ],
  "target_id": null
}
```

## What the client shows once the server sends it

The app reads these fields already; until they are in the message it draws what it did before.

- `via_command` on a message, `{ "name", "kind", "user_id", "display_name" }`, for "name used /command" above an answer.
  `kind` is `chat`, `user` or `message`; the two last are shown without a slash.
  Bots receive the same facts in `interaction_metadata`.
  A private answer needs nothing: the app remembers the commands it ran, by the id the answer names.
- `style: "success"` on a button, for Discord's green ones, which arrive as `primary` today.
- `emoji` on a button, the name of a custom emoji beside or instead of the label.
  Today a picture alone arrives as the label `:name:`, which the app draws as the picture, and one beside words is lost.

## Known gaps on the client side

- A bot that deletes a private answer cannot take it off the screen; only its buttons stop working.
- A private answer has no line about its command on the person's other devices.
- The role list of a form holds the roles somebody has, because only role managers may read the full list.
- A link written `[words](address)` in an embed is not drawn as a link.
- A title of an embed that is a link is drawn as plain text, so that nothing in it leads anywhere else.
