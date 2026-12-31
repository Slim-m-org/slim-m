# Wording table

One word for each kind of action and name, so two panes never say the same thing two ways.
The strings live in `client/packages/app/lib/src/action_labels.dart`; a gate in `test/gates/wording_gate_test.dart` fails if a retired spelling returns.
The copy limits under Settings copy are enforced by `test/gates/settings_copy_gate_test.dart`.

## Verbs

- Create for a server-side object: Create channel, Create category, Create role, Create invite, Create emoji, Create clip, Create bot, Create webhook, Create a reset code.
- Add reaction for a reaction, everywhere (hover toolbar, context menu, picker). A reaction is attached to a message, not created.
- Remove for taking someone out of the Space: "Remove from Space...", the "Removed" tab of Members and the "Remove members" permission. Never kick.
- Ban stays its own word, because it is a different action.
- Eject from call disconnects somebody now and lasts no longer than that: "Eject from call...", or "Eject from call in #name..." where the viewer is not in that call. It sits on the top level of every surface for a person in a call.
- Remove access to #name is the lasting one, under Moderate, and "Give access back" undoes it. Never "Remove from #name", which reads as taking somebody out of a call.

## Names

- Space is the one word for a deployment inside the app. The sign-in screen's Server field is the address of the thing being connected to and is a separate owner decision.
- Settings > Media and cache is this device's media and cache options.
- Settings > Desktop is how the app behaves on this device: start on login, startup splash, message page size.
- The Space settings list has three headings: Space, People and Server.
  At most 13 pages stand under them, each named for what people look for and never for how it works.
- Space settings > Space > Messages and files is how long messages stay, what an upload may be and the canvas cap.
- Space settings > Server > Server health is whether the server is well: alerts, backups, clean-up, load and logs.
- The Space's own picture is the "Space picture", never its icon.

## Patterns

- One empty state for a settings or admin list: `SettingsEmpty`, a sentence in a card at the top left. Inside an existing card use `SettingsEmptyLine`.
- One create button per pane, in the title bar when the pane has one. A list does not repeat it.
  On a phone it is a plus with the same name for a screen reader.
- A card whose edits wait has no Save button of its own: the save bar appears under it with the first change, with Discard beside Save.
- Leave out a section title that would repeat the title of its page or tab.
- Pages that belong together are tabs of one page ([decision 0181](../decisions/0181-one-short-space-settings-list.md)).
  A tab is one or two words.
- A choice says what happens, not how much of it: "Keep messages: 90 days" and "Remove from photos: Location".
- Sibling destructive buttons sit at the card's own inner padding, with no extra wrapper.

## Settings copy

A settings row is a few words, and says what the setting does in plain terms.
Concise and clear, always.

- A row label is at most 5 words.
- A description, when the label does not already say it, is at most 12 words and one sentence.
  Ideally it fits on one line on a phone.
- Say what the setting does, never how it is implemented: no relay, encryption, token or protocol detail in the row.
- Never state a default ("Off by default"): it goes stale the day the default changes.
- Do not invent a "Learn more" unless the page it opens exists.
- Detail a member does need goes in the docs, and the row links nothing.

The numbers come from the audit of every row at the time the gate landed.
The longest label that read well was 5 words ("Require Face ID or fingerprint", "Message, mention and error sounds").
The longest description that read well was 12 ("Install a new version with your package manager while slim-m starts").
A tighter cap would force rewrites that lose meaning, and a looser one would admit the three-line paragraphs this rule exists to stop.

The gate reads `description:` arguments, named description constants, and the `label:` of `SettingsToggleRow` and `SettingsSelectRow`.
Exceptions go in `client/packages/app/test/settings_copy_allow.txt`, one `path|start of the text` per line, and each needs a reason in the pull request that adds it.

### Dropdown rows and Advanced

A dropdown row keeps its description under the label, never inside the open menu or sheet.

A setting belongs under Advanced when it is rarely changed and a wrong value can make calls or media worse, such as echo cancellation or automatic gain.
Advanced rows look like every other row; only the folded header row ("Advanced", the current state, a chevron) tells them apart.

### Detail that left the rows

- Spotify: the token stays on this device and turning the switch off deletes it.
  To revoke slim-m on Spotify itself, use the apps page of the Spotify account.
- Analytics: turning it off hides the numbers but keeps what was already recorded.
- Dock host access: the data store holds up to 256 entries and 64 KB, no other module can read it, and uninstalling deletes it.
  Posting is limited to where the person running the module could post, and is rate limited.
- Push-to-talk: the key is ignored while the message box has focus, and never opens the microphone there.
- Channel join muted: to stop people speaking, deny Speak instead.
- Keep messages: nothing is deleted while it says Forever.
- Slow mode: a member who can manage the channel is never slowed.
- Gif autoplay: on hover or tap holds a gif on its first frame, which saves battery, and gifs pause while the window is in the background.
- Attachment preview quality: a lower setting decodes smaller, so more fit in the image cache, and opening one always shows full resolution.
- Image cache: a lower limit saves memory, and images redraw a moment slower when scrolled back to, without being downloaded again.
- Startup splash: the value is a minimum, so a slower start is never held back further.
- Lock screen preview and app lock: the server never sees a face or fingerprint, and app lock only gates an already signed-in app.
- Block list: blocked people are not told, stay in the member list, and unblocking restores everything.
- Reports: nothing in the list says who looked at a report or what they decided.
