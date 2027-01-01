<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# What a new account does before it is in

A Space can ask new people for one or several steps.
Until the last one is done the account waits: it exists and is signed in, and has none of a member's rights.
[Decision 0172](decisions/0172-join-checks.md) says why it is built this way.

## The steps

| Step | Ends when | Setting | Default |
| --- | --- | --- | --- |
| `rules` | the person accepts the rules | `putJoinGate` | off |
| `link` | they link a Discord or Slack account that was in the copied place | `known_account` | off, and only where a copy exists |
| `email` | they enter the code sent to their address | `email` | off, and only where the operator set up a mail server |
| `approval` | somebody lets them in | `approval`, `returning` | off, both of them |

- The steps can be done in any order. All of them are needed, with one exception: being let in ends `link` and `email` too. The rules stay, since only the person can accept them.
- "Invited people skip the approval" (`invite_counts`) is off by default, so approval means everybody. When it is on, an invite counts if whoever made it may let people in (KICK_MEMBERS) and is not timed out. It stands in for `approval` alone, never for `returning`, `link` or `email`.
- Turning a step on touches nobody who is in. Turning it off lets in whoever waited for nothing else.
- The first account, bots, and everybody who was a member already never wait. Trial accounts wait like anybody else.
- One account of the old place lets in one person. Unlinking it while waiting opens `link` again, and the link is looked at once more at the moment the last step ends.
- Whom a waiting account unlinked is remembered until it is let in or 30 days are over, and a ban covers them.
- An account that waits for more than the rules for 30 days is deleted. The time starts when somebody first saves the settings above, since before that nobody may have an app that shows who waits.

## Routes

| Route | For | What |
| --- | --- | --- |
| `GET /version` | anybody | `join_checks`: what to expect, for the sign-up screen |
| `GET /join/status` | the account | the open steps |
| `POST /space/rules/accept` | the account | ends `rules` |
| `POST /me/links/{discord,slack}/start` and `/complete` | the account | ends `link` when the account was in the copied place |
| `POST /join/email`, `POST /join/email/confirm` | the account | ends `email` |
| `GET /join/requests` | KICK_MEMBERS | who waits, and why |
| `POST /join/requests/{user_id}/accept` | KICK_MEMBERS | lets in |
| `POST /join/requests/{user_id}/decline` | KICK_MEMBERS, with `ban` also BAN_MEMBERS | turns down |
| `GET`, `PATCH /space/join-checks` | MANAGE_SERVER | the settings |

## In the app

Ask `GET /join/status` after every registration and every sign-in where `/version` has `join_checks`.
`waiting: false` means in.
`steps: ["rules"]` alone is the join gate as it always was: the socket opens, and the app asks for the rules where the message box stands, or in a banner on screens without one.
With any other step the account may only use its own routes.
Everything else, the socket's ticket included, answers 403 with `code: "join_pending"`, so that code means "show the waiting screen" wherever it comes from.
What works: `/join/status`, `/join/email`, `/space/rules`, `GET` and `PATCH /me`, linking Discord and Slack, the password and two-factor routes, registering for push, signing out, deleting the account, `/account/keep`, and reading the rules channel.

There is no live connection while waiting.
Ask `/join/status` again every 10 seconds for two minutes, then every 30, and only while the screen is seen.
None of that keeps a sleeping server awake.
A 401 there means the account is gone: turned down, or 30 days are over. The two are not told apart.

Members get `join_gate.changed` with the `user_id` and `member.joined` once somebody is in, and only then the welcome message is posted.
Whoever may let people in gets `join_requests.changed` and reads the list again.
Nobody else is told anything about an account that waits, bots and modules included: `/users/{user_id}` answers as if it did not exist, and whatever is done to it or by it sends no event with its id.
The same goes for every other route that takes an id: links and their pictures, notes, reports, rights, allowed people for quiet hours, tiles on a board, what a module adds to a profile, and a person named in a bot's command.
Each answers a waiting id the way it answers an id nobody has, and only KICK_MEMBERS gets the real answer.
`GET /members/last-online`, the member count of a role and the member list leave the account out for everybody.
A channel's own row for the account is left out of what a Discord-compatible bot reads, and stays when that bot sends its list back.
Bots are told of those rows just before they are told that the person is in, and for one minute after that a list without the row still keeps it, since the bot may have built it before.
What is done to the account is as quiet: a name, a nickname, a timeout, being silenced in calls, a role, accepted rules, a kick or a ban and its end, one by one or several people together.
Each of those sends `join_requests.changed` instead.
The server decides that in one place, `tell` in `http/joining.rs`, and a test keeps every other file from publishing such an event itself.
A second test, `member_lists_gate`, holds every query that goes through all accounts or everybody with a role: it leaves waiting accounts out or says there why not.
What is recorded is a separate matter: whoever holds VIEW_MODERATION_HISTORY reads there, and hears live from the Discord-compatible gateway, what moderators did to an account that waits.
Whoever holds MANAGE_SERVER without that right reads the settings part of the audit log, where a changed role or channel row names the id of whom it was changed for.
The native list of a channel's rows names it too, for whoever holds MANAGE_ROLES there.

Two pushes go with this, both as the relay's kind `admin_alert`, which every app shows by its title and body.
Whoever is let in by somebody else, or by a changed setting, gets "You're in" on their devices.
Whoever holds KICK_MEMBERS gets the number of people who wait, at most once in ten minutes and never with a reason or a name.
The first notice comes 30 seconds after somebody begins to wait for approval, so that people who come together make one.
Somebody who can still end the wait alone, with a link or an email, counts only after ten minutes.
Quiet hours, "Do not disturb", notifications set to nothing and muted server alerts leave somebody out, and nothing is sent afterwards.
No message is pushed to an account that waits.

The screens are in `features/join_wait`.
`JoinWaitController` decides whether the account waits, `SyncHold` keeps the socket closed meanwhile, and the router sends every other page to `/waiting`.
The app remembers per server that the account waits, so the next start opens on the waiting screen instead of a broken connection.
Whoever may let people in finds them under Space settings, Joining and invites, and a banner above the shell says that somebody waits.
Everything else about joining is on that page as well.

An app from before the checks does not know the code: it shows an almost empty channel list and "Offline, retrying" until the account is in.

## Words

For the sign-up screen, from `join_checks`:

| Field | Words |
| --- | --- |
| `approval: "always"` | An admin checks new people here. That can take a while. |
| `approval: "sometimes"` | An admin may have to let you in first. |
| `link` | You will be asked to link your old Discord or Slack account. |
| `email` | You will be asked to confirm an email address. |

For the person who waits:

| Step | Words |
| --- | --- |
| `approval` | An admin checks new people here. You can close the app and come back later. |
| `link` | Link the account you had in the old place. |
| `link.not_found` | That account was not in the old place, or somebody came in with it already. Link another one, or wait until somebody lets you in. |
| `email` | Enter your email address and we send you a code. |
| after sending | If this address can be used here, a code is on its way. |
| `email.available: false` | Emails cannot be sent right now. Somebody can still let you in. |

They are never told that they may have been recognised.
The words for `approval` are the same whatever the reason, and the app must not add any.

For whoever lets people in, from `reasons`:

| Reason | Words |
| --- | --- |
| `approval` | (nothing: the list already says it) |
| `returning` | May be somebody who was banned |
| `link` | Has not linked an old account yet |
| `not_found` | Linked an account that was not in the old place |
| `email` | Has not confirmed an email address yet |

Where `powerful_role` is set, show it next to the name: "Comes in as" and the name of the role.
Where `can_accept` is false, whoever looks could not give that role by hand, and the button is off with the words "Somebody who may give this role has to let them in".

`returning` gives no name and does not say what matched, because a family or a school shares devices and addresses.

## Errors with a code

| Status | `code` | When |
| --- | --- | --- |
| 403 | `join_pending` | the route is not for somebody who still waits |
| 403 | `join_role_needed` | letting in somebody with a role that the caller could not give |
| 409 | `join_step_unavailable` | turning on a step this server cannot offer |
| 409 | `join_step_closed` | asking for a mail code without the step `email` |
| 400 | `email_code_wrong` | wrong, expired, used or tried too often |
| 409 | `email_taken` | another account proved the address in the meantime |
| 409 | `join_already_in` | turning down somebody who was let in meanwhile |

## Mail codes

Six digits, good for 15 minutes and for five tries.
An account may ask once a minute, three times an hour and six times a day.
One network may ask 20 times an hour and 60 times a day, all its accounts together; for IPv6 that is a /48.
One address gets six mails a day, and three of them at most for one network, so nobody can use up a stranger's.
The whole server sends 100 an hour at most.
Reaching the limit of an address is not told, because it would say that the address was used here.
An address that belongs to an account already gets a mail that says so, and no code.
