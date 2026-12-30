# First-run onboarding

A new member goes straight into the conversation, and a short setup waits for them on the home.
Why is in decision [0161](../decisions/0161-the-first-minutes.md).
It is separate from the sign-in screens in `features/auth`, which only get a person into a Space.
This flow starts after they are in.

## Why

A new member used to land on an empty pane that listed keyboard shortcuts.
Nothing said who they were joining, that a picture could be set, that notifications were off, or where the voice channels were.
The flow answers those four things and gets out of the way.

## Who is new

An account is new when all of these hold:

- the account was created less than a day ago
- the local store holds no message written by the account
- setup was not already finished or skipped for this account on this Space

A new member is taken to the landing channel once the first sync has brought the channels.
It happens once, and not when they opened something themselves in the meantime.
Whoever runs the Space stays on its home, where their own list is.

An account older than a day, or one that has already written something, is taken nowhere.
That covers a returning member who signs in on a new device.

## When setup shows

- From "Get started" on the home, for as long as it was not finished or skipped.
- From Settings.
- By itself when a trial account is kept.

## Old messages

Where a Space was copied from Discord or Slack and somebody from there can still be claimed, a new member sees one page before the conversation.
It names the place, links the account they had there, and says how many messages became theirs, or that none came with that account.
The other ways, "This was me" and a claim code, stand under it, alone where the server cannot link accounts.
A trial account is asked for a password first.

- It is not shown to somebody who has linked, claimed or asked already, or where nothing was copied.
- It comes back after a restart, and after a sign-in in the browser, until "Not now" or "Continue".
- Somebody who joined before the page existed gets one line above the shell instead, which "Dismiss" ends.

`GET /me/claim-request` says where the Space came from (`copied_from`), to members only.
The answer is kept on the device under `slimm.old_messages.<space>|<account>`, so another device asks once more unless something was linked or claimed.

## What is remembered

One flag per account and per Space, kept in the device's preferences under `slimm.first_run.done.<space>|<account>`.
It is written the moment the flow is finished or skipped, so a restart mid-flow shows it again and a restart after never does.
Running setup again from Settings ignores the done flag for that run and writes nothing new.

## Steps

Every step has Continue and "Skip setup".
"Skip setup" ends the whole flow, not just the step.
A step is never required to be filled in.

1. Welcome: the Space icon, name and description, and who invited them when that is known.
2. You: picture and display name (the Identity card from Settings), and optional pronouns.
3. Notifications: choose what to be notified for, then allow system notifications where the platform asks.
4. Voice check: pick a microphone and speaker, and watch the level once a call is open. It never blocks, and a Space without calls does not have it.

After the last step, the flow closes on the Space's first readable text channel, with a one-time hint about the voice channels.

## Surface per width

Width decides, never platform (`desktop-vs-mobile.md`).
Below 600 it is a full-screen stepped page with the actions pinned to the bottom edge at touch size.
At 600 and above it is a centred card, at most 520 wide, over the dimmed shell.
It is a first-run overlay above the routed tree (surface rule 7), so it sits above the shell and nothing underneath takes focus.
A resize across 600 keeps the step and what was typed.

## Copy

Short, plain, no exclamation points, one verb per action (`wording.md`).

- Welcome: "Welcome to {space}", then the description, then "{name} invited you." when known.
- You: "Set up your profile", "Add a picture so people know it is you."
- Notifications: "Choose your notifications", "You can change this any time in Settings."
- Voice check: "Check your voice", "Pick the devices a call uses."
- Buttons: Continue, Back, Skip setup, Finish, Allow notifications.

## Skip and finish

Skip setup on any step writes the done flag and closes the flow without moving the member.
They stay where they were.
Finish writes the done flag and moves the member to the landing channel.

## Landing channel

The oldest text channel the member can read, ties broken by rail order.
That is the channel a Space starts with, usually #general, which is where a newcomer is expected.
The busiest channel was tried first and dropped a new member into the middle of a long test thread.
A voice channel or a DM is never chosen, and the local store only holds channels this member can read.
With no text channel the member stays on the empty pane.

## Accessibility

Every control is reachable by Tab in reading order, and the first field of each step takes focus.
Continue takes focus on each step, so Enter moves on, and Escape does nothing so setup is never skipped by accident.
The step counter and each step title are spoken as a header.
Transitions between steps use the standard fade and collapse to nothing under reduced motion.

## The home

While setup is owed, the home greets the member by the Space's name and offers "Get started".
Keycaps show on a layout with a keyboard and are absent on touch.

## A new owner

The one page a new owner can meet asks for the Space's name, and only while it still has the name every Space starts with.
Skipping it is remembered on the device.

After it comes "Next steps", a card on the home and one row above the channels below 600 wide.
Each row opens the place that already does the thing: the invite sheet, the Space's pictures, the setup above, moving from Discord, and the full Space setup.
A row that is done has a check mark.
"Hide" puts the card away on every device.

## Settings

Settings > Troubleshooting has a Setup card with a "Run setup again" row.
It is findable in settings search.
