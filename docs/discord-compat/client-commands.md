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

## What an answer shows of its command

- `via_command` on a message, `{ "name", "kind", "user_id", "display_name" }`, for "name used /command" above an answer.
  The app writes "Someone you blocked" in place of a person the reader has blocked.
  `kind` is `chat`, `user` or `message`; the two last are shown without a slash.
  The server writes it down when a bot answers its own interaction (`interaction_id` on the send) and checks that it is, so no bot can put a command in somebody's mouth.
  It is for people to see: a bot on the native API gets none, and one on the compatible API gets `interaction_metadata` as before.
  There is none where the bot answered in private first, so that a private use never becomes public.
  A private answer needs nothing: the app remembers the commands it ran, by the id the answer names.
- `style: "success"` on a button, for Discord's green ones.
- `emoji` on a button, the name of a custom emoji beside or instead of the label.

## A bot in a call

A bot that is in a call and not deafened hears everybody, so the app says "Can hear this call" wherever it shows who is in one.

| Place | How |
| --- | --- |
| Tile | The words, or the headphones mark where the tile is too small for them |
| Channel rail | The headphones mark behind the Bot tag |
| Canvas | The words in the list of people, the mark on the faces |
| Member list | Headphones in the mark that names the channel, which stands under the bot's name |
| Member card | The words under that mark |

A screen reader hears the words everywhere.

## Known gaps on the client side

- A bot that deletes a private answer cannot take it off the screen; only its buttons stop working.
- A private answer has no line about its command on the person's other devices.
- The role list of a form holds the roles somebody has, because only role managers may read the full list.
- A title of an embed that is a link is drawn as plain text, so that nothing in it leads anywhere else.

## Threads that bots start

- A private thread comes in `GET /channels` like a channel, with its own name and `private_under`.
  The app lists it under Threads of the channel it belongs to, with the ordinary ones, and tells two of them apart by name.
  It has a row in the channel list, under that channel, only while it is open or while somebody waits for the reader there.
  It has a mark that it is private, and its header says which channel it belongs to.
- Its settings have only what a private thread has: the name, slow mode, the lock, whether its members may add people, the people, and deleting it.
  Permissions, retention and a notification default come from the channel above, and the server refuses them there.
  Putting one away has no page: the native API cannot do it.
- Everybody in one opens its settings from the channel's menu and sees only the people there, and can leave from there or from the menu itself.
  Who may add somebody is `may_invite` in `GET /channels/{id}/thread-lock`.
  Whoever manages channels sees every private thread anyway, so the app does not offer them to leave.
- A public thread has a name that only bots see.
  People see the message it hangs off, and in the thread the title "Thread", so two threads differ only by their messages.
  The name could stand in the thread's title once the native thread carries one.
- A locked thread refuses the message (403), and `permissions` of the channel lacks Send Messages.
  Whoever has it open is told at once: locking sends `overwrite.changed` for the thread to those who see it, and `GET /channels/{id}/thread-lock` says how it stands.
  For a public thread the app should ask `getChannelPermissions` before it shows the composer.

## Text written for Discord

- **Code** opens and closes anywhere in a line, as on Discord.
  Marks are read from left to right, and two that each begin a line belong together whatever is between them.
  Unlike Discord, a mark that is only spoken of in a line does not take the mark of the block below it, and a block on one line in bold or struck through words stays inline code.
  The server reads blocks the same way for mentions and for running code; both sides share `tests/fixtures/code_fence_vectors.json`.
- **Times** (`<t:seconds:style>`) are drawn in the reader's own time zone and 12 or 24 hour clock, for everybody's messages.
  Relative ones count on, and the whole time is in the tooltip and read out.
  Dates in numbers are written year first, as everywhere in the app.
- **Links with words** (`[words](address)`) are drawn in what bots and webhooks write and in imported messages, with the real host behind them.
  The rules are in the addition to [decision 0138](../decisions/0138-canvas-note-style-and-in-place-editing.md).
  A preview of one line and a reply show only the words, whoever wrote them.
  Words that look like a file or an address of their own keep the address beside them there too.

## Laid-out messages (components v2)

Some bots send a message as a layout instead of a text with embeds.
12 of the 40 bots looked at do, among them ticket and music bots.

### On the wire

Only a bot can send a `layout`: a list of pieces, in the order they are read, with `content`, `embeds` and `components` left empty.
The server fills those three itself from the layout, so an older client, search, notifications and replies show the same words, pictures and controls, and a layout cannot say something else to a new client than to an old one.
A text behind a spoiler is one there too, so a notification does not give it away, and a picture behind one is left out.
A message keeps its layout in a table of its own (`message_layouts`), beside the flat form.

| Piece | Discord's type | Holds |
| --- | --- | --- |
| `text` | 10 | message text |
| `section` | 9, with 11 or 2 beside it | one to three texts, and a `thumbnail` or a `button` |
| `gallery` | 12 | one to ten pictures |
| `file` | 13 | one of the message's own files |
| `divider` | 14 | `line` and `large` |
| `container` | 17 | other pieces, but no container; `accent` and `spoiler` |
| `row` | 1 | buttons, or one menu |

- A message has at most 40 pieces, counted with those inside others, 4000 characters in all its texts, and 40 pictures.
- A picture is one of the message's own files (`attachment_id`) or one elsewhere.
  A client only gets a token for the latter (`image_token`), so no reader's address reaches the other server, and one the server would not load comes without a token.
- Over the native API an edit replaces the whole layout, and one without a layout takes it away.
  Over the compatible API an edit that names no pieces leaves them, and an empty list of them is refused, as on Discord.
  The `message.components` frame carries the new layout with the new controls.
- What a layout covers is covered everywhere: its files are spoilers for older apps and notifications, its texts stand between the marks of one, and its controls are left out of the flat rows.
  A file named `SPOILER_` is covered wherever the layout shows it.
- A layout without a word in it says "Picture", "Hidden picture" or "Message without text" in its flat form.
- A retry with the id of a message that says something else changes nothing.
- An answer that only one person sees takes a layout too.
- The bot reads back what it sent, with the numbers and defaults Discord adds and without the keys it left empty.
  Once a message is laid out, Discord never lets it become plain text again, and neither does the compatible API.

### What the app draws

- A client that knows layouts draws one instead of the text, the embeds and the rows.
  If any piece is of a kind it does not know, it draws the flat form, which says all of it.
- Text is ordinary message text: a link shows where it leads, a link button has its host below it, and a name is only a mention where it names somebody.
- A section keeps its picture (80 by 80) on the right; a button goes below the texts where the column is narrower than 300.
- A gallery is a grid of two or three columns that shows all its pictures.
- A file is a file row at its place and is not listed a second time below the message.
- A container is a frame like that of an embed, with the bar at its left edge only where it has an `accent`.
- Never more than 40 pieces and ten pictures in a gallery are drawn, whatever a server sends.
- Copying and quoting take the flat text, which is in reading order.

### Not there

- A picture from elsewhere does not open in the viewer, as in an embed.
- A webhook that a person made cannot send layouts; one that tries is refused, also with content beside it.
  One that a bot made through the compatible API posts as that bot, so it can.
- An older app has no picker for a menu of people, roles or channels, and offers at most 25 of them.

## Menus of people, roles and channels

Discord's menus 5 to 8 carry no options: whoever opens one picks from what they can see.
Such a menu has `picks`, with the kinds of the form fields below, and `channel_kinds` where only some channels are taken.

- The app opens the picker of a form with the reader's own list, so nobody reads the name of a channel that is hidden from them, and everybody can be found.
- The values of the press are ids.
  The server checks that each exists, that the person who pressed may see it, and that its kind is one the menu takes.
- `options` is for apps that do not know `picks`, and holds at most 25.
  In a public message these are the channels that everyone may view, in a private answer those its reader may view, and only roles that somebody has.

## Forms with more than text fields

7 of the 40 bots wrap their fields in labels (18), and some of those put something else than a text field inside; 2 use the newest kinds.

### What the server does

It takes every kind in the table below from a bot and gives it to the app as a field with a `kind`, see `BotFormField` in `schema/openapi.yaml`.
Native bots can use the same fields.
Only the colour picker (28) and a component that is `disabled` are refused, with an error at their place, and no form opens for the person.
A form of nothing but texts is refused too, since the native form needs a field.

The app sends what was typed in `fields` and what was chosen in `choices`.
Each choice is checked against what the bot offered and what the person can see.
The bot gets it back in the layout it sent, with Discord's numbers and the objects behind them in `resolved`.

An app that knows only text fields shows one for every field, with "Update the app to answer this" in it.
What the bot chose from the start is sent when the person leaves it alone; what they type there is refused with a sentence that says to update.
Its "Submit" stays off while a required field has nothing in it, so a form that needs a choice can only be sent from a newer app.

### How the app draws it

Each field is its label, the description in small text below it, and then the control.
Texts between the fields are drawn like a message.

| Type | Control | How it looks | Answer |
| --- | --- | --- | --- |
| 4 | text | A text field. | the text |
| 3 | menu of up to 25 texts | A field that finds the option by name and opens the list below itself, inside the form. Each choice becomes a row with a button that clears it. | the chosen values |
| 5, 6, 7, 8 | person, role, both, channel | The same field, over the people, roles and channels the person sees. `default_values` are chosen at the start, `channel_kinds` limits the channels. Threads are not offered. | their ids |
| 19 | files | Buttons that open the file picker (on phones one for photos and one for files), with the added files as rows below. Files can also be dropped on the field or pasted. | the uploaded files |
| 21 | one of two to ten | Radio buttons, with the option's description below its label. | the chosen value, or nothing |
| 22 | any of one to ten | Checkboxes. At `max_values` the others cannot be ticked. | the chosen values |
| 23 | yes or no | One checkbox with the label beside it. | true or false |

- The lists open inside the form, because the form is a sheet or dialog itself (`docs/design/desktop-vs-mobile.md`, rule 4).
- "Submit" stays off until every required field is filled, each choice has at least `min_values`, each text its `min_length`, and every file is uploaded.
- What was entered stays when the form is refused, and the reason stands in the form.
- A form that asks for files says beside the field that they go to this bot, which can download and keep them.
- `file_types` is checked after the upload, because only then the server has said what the file is.
