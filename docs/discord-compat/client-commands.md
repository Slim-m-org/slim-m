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

## What the client should do next

1. Read `GET /channels/{id}/app-commands` when the person types `/`, and show every command with its bot, description and options.
   Entries of kind `user` and `message` belong into the menu of a person or a message.
2. Give each option its own field by `type`: text, whole number, number, yes or no, person, channel, role, with `choices`, `min_value`, `max_value`, `min_length` and `max_length` applied while typing.
   A command with subcommands shows them first; the chosen one wraps the values, up to two levels deep.
3. For an option with `autocomplete`, call `POST .../app-commands/{commandId}/suggestions` with the options so far and `focused` on the open one, after a short pause in typing.
   The answer takes up to 3 seconds and may be empty.
4. Run it with `POST .../app-commands/{commandId}/run`.
   People, channels and roles go by their slim-m id; the server turns them into the numbers a bot knows.
   Keep the `id` of the run: `interaction.answered`, `interaction.form` and a private message name it, so the client can show a pending state and end it.
5. Options of type 11 (a file) are refused for now: a command cannot carry a file yet.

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

## Known gaps on the client side

- Markdown in the description and the fields of an embed is drawn as plain text.
- Buttons of one row get uneven widths.
- A private answer leaves the screen after 2 minutes, while its buttons work for 15.
- A bot that deletes a private answer cannot take it off the screen; only its buttons stop working.
- Nothing says "name used /command" above an answer; bots receive that in `interaction_metadata`, the native message does not carry it.
- Discord's green buttons are shown as primary ones, and a custom emoji on a button as its name.

## Threads that bots start

- A private thread comes in `GET /channels` like a channel, with its own name and `private_under`.
  The app lists it as an ordinary channel in the category of the channel it belongs to, so two of them are told apart by name.
  It should stand under that channel, with a mark that it is private, and without the permissions page, which the server refuses there.
- People cannot add somebody to a private thread or leave it in the app yet.
  `GET`, `PUT` and `DELETE /channels/{id}/thread-members` are there for it.
- A public thread has a name that only bots see.
  People see the message it hangs off, and in the thread the title "Thread", so two threads differ only by their messages.
  The name could stand in the thread's title once the native thread carries one.
- A locked thread refuses the message (403), and `permissions` of the channel lacks Send Messages.
  For a public thread the app should ask `getChannelPermissions` before it shows the composer.
