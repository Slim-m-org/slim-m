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

## Laid-out messages (components v2)

Some bots send a message as a layout instead of a text with embeds.
12 of the 40 bots looked at do, among them ticket and music bots.

### What a person sees today

The server flattens the layout, in reading order: all texts become the message's text, pictures become picture embeds below it, and buttons and menus become rows at the bottom.
Everything can be read and pressed, but what belongs together is torn apart: a button beside a text ends up under the whole message, the coloured frame and the dividers are gone, and there are at most five rows of controls.
A picture that the bot uploaded with the message is shown among the attachments, not at its place.
The bot reads its own message back as it sent it.

### What the server has to send for it

Nothing yet: the native message has no field for a layout.
Proposal: an optional `layout` on the message, a list of the pieces below, with people, channels, roles and emoji already in the native spelling, and controls in the shape that `components` has today.
Text, embeds and rows stay filled as now, so that an older client, search, notifications and replies need no change.
A client that knows `layout` draws it instead of the text, the embeds and the rows.
Server and client are done together, in one change with its own entry in `schema/openapi.yaml`.

### What the app must draw

| Type | Piece | How it looks |
| --- | --- | --- |
| 10 | text | A block of message text with the usual Markdown. Blocks stand below each other with the space between paragraphs. |
| 9 | section | One to three texts on the left, and one thing on the right at the top: a picture (11) or a button (2). In a narrow window the picture stays on the right and gets smaller; a button goes below the texts. |
| 11 | small picture | About 80 by 80, cropped to fill, rounded like an attachment. It opens like any picture. `description` is its text for screen readers. |
| 12 | gallery | One to ten pictures or videos in the grid that several attachments already use. Each has a `description` and may be a spoiler. |
| 13 | file | One attachment of the message, drawn as the usual file row at this place, and then not a second time below the message. |
| 14 | divider | Space above and below, small (1) or large (2), with a thin line unless `divider` is false. |
| 17 | container | A frame on the raised surface with the other pieces inside, at most as wide as an embed. `accent_color` is a bar at its left edge like that of an embed; without it there is no bar. `spoiler` hides all of it until it is clicked. |
| 1 | row | Buttons or one menu, as today, at its place in the layout. |

- A container holds rows, texts, sections, galleries, dividers and files, never another container.
- A message has at most 40 pieces, counted with those inside others, and 4000 characters of text in all of them.
- An unknown type is left out, and the rest is drawn.
- Pictures from other servers go through the same path as embed pictures, so that no reader's address reaches the other server.
- Pressing works as today: the control's `custom_id` goes to the server, and pending and disabled look the same inside a container.
- "Copy text" and quoting a message take the texts in reading order.
- An edit can replace the whole layout, which music panels do every few seconds. A picture that stays the same must not flicker, and the message must not jump while it is read.

## Forms with more than text fields

7 of the 40 bots wrap their fields in labels (18), and some of those put something else than a text field inside; 2 use the newest kinds.

### What a person sees today

A label with a text field works: its label is the field's label, and its description is shown as the placeholder when there is none.
Plain text between the fields is left out.
A form with anything else in it is refused as a whole; the bot gets an error that names the field (`This server only shows text inputs in a modal.`), and no form opens for the person.

### What the server has to send for it

The native form holds only text fields, and its answers are one text for each field.
Proposal: a `kind` on `BotFormField` (absent means text), with `options`, `min_values` and `max_values` as a menu on a message has them and a `description` of its own, and answers that may be a list of texts as well as one text.
An older client would show an empty text field for such a control, so the client has to say that it can draw them; without that the server refuses the form as today.

### What the app must draw

Each field is its label, the description in small text below it, and then the control.

| Type | Control | How it looks | Answer |
| --- | --- | --- | --- |
| 4 | text | As today. | the text |
| 3 | menu of up to 25 texts | The menu of a message, at full width. With `max_values` over 1 it stays open and shows a tick at each choice. | the chosen values |
| 5, 6, 7, 8 | person, role, both, channel | A search field with the results below it, like the member search, and the chosen ones as chips. `default_values` are chosen at the start, `channel_types` limits the channels. | their ids |
| 19 | files | The attachment picker with the chosen files as rows, up to `max_values` (at most 10). `file_types` limits what can be picked. | the uploaded files |
| 21 | one of two to ten | Radio buttons, with an optional description for each. | the chosen value, or nothing |
| 22 | any of one to ten | Checkboxes, with `min_values` and `max_values`. | the chosen values |
| 23 | yes or no | One checkbox beside the label. | true or false |
| 10 | text between the fields | Message text, with no answer. | none |

- `required` is true when it is absent. "Send" stays off until every required field is filled and each choice has at least `min_values`.
- What was entered stays when the form is refused, and the reason stands at the field.
- Five fields are the most, so the dialog scrolls in a small window and "Send" stays visible.
- Order of work, by use: menus of texts, then people, roles and channels, then the rest.
