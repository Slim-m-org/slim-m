<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0172 - A new account can wait on one or several steps

Status: accepted, 2026-12-27.
Builds on the join gate, which already kept a new member to the rules channel.
[docs/join-checks.md](../join-checks.md) has the steps, routes and words.

## The question

In a Space that anybody can join, a banned person registered again within a minute.
An account needs no mail address and no phone number, and we do not want to collect either.

## Decision

There is one way of waiting: the row an account has in `pending_members`.
It names the open steps, and the account is in when none is left.
Each Space chooses its steps, and turning one on never touches anybody who is in.

### Two depths of waiting

An account that only has the rules left is capped by its permissions, as before.
An account that waits for anything else is held: it is nobody to the others yet.
The view `held_members` is the one place that says who that is, and every query and trigger reads it.
It is no generated column, because the backup reads the database without writing to it, and SQLite 3.45 and older cannot copy a table with one that way.
Many routes ask for a sign-in and no permission, such as the member list, so the cap alone would not have been enough.
A held account is therefore refused on every route that is not on a short list, and a new route is closed to it until somebody lists it.
It gets no socket, is on no member list, cannot be mentioned or written to, and its requests do not count as visits, so it cannot keep a sleeping server awake.

### Approval

Letting in and turning down take KICK_MEMBERS, because whoever may put a member out may decide who comes in.
Turning somebody down with a ban also takes BAN_MEMBERS.

Approval means every new person, so invites do not count unless a Space turns on "Invited people skip the approval".
Then an invite counts when whoever made it may let people in right now and is not timed out.
An invite of any other member does not count, or one friend inside would undo the setting.
It never stands in for the other steps.

Turning somebody down deletes the account.
That frees the name, and drops a linked Discord or Slack account without holding it against the copied person.
Being let in by hand also ends `link` and `email`, since somebody with the right to do so has looked.
It does not end the rules.

An invite may bring a role, and the account holds it from the start.
Letting such a person in puts the role to use, so when it lets somebody manage or moderate, it takes the right to give that role by hand.
The list names the role, so nobody lets in an administrator without knowing it.
Turning the approval off lets in everybody who waited for it, whatever their role; that takes MANAGE_SERVER.

Somebody who waits for 30 days is deleted.
That clock starts no earlier than the first time somebody saves these settings.
Before that nobody may have an app that shows the list, and an account that nobody could see must not be deleted for waiting.

### People who return after a ban

While the check is on, the server keeps marks of where each account signs in from: its network address and the random id its install of the app sends.
When an account is banned, a new one with the same mark waits for approval for the next 30 days.
It is never refused outright, because a family or a school shares an address.
It is off by default for now, see "Later" below.

- A mark is an HMAC under a random key, and that key lies in the database sealed under the data key. The database alone is therefore not enough to try an address against a mark. IPv6 counts by /64.
- Where the file of the data key lies beside the database, which is how a server starts out, a copy of the whole folder has both. Only a data key kept elsewhere changes that.
- The key moves along when the data key is changed or a Space moves. When the data key is lost, the server makes a new one and deletes the marks, the proven addresses and the open codes, which nothing could match any more.
- The address is the one the limiter found, with its rules about trusted proxies. A private address, or that of a proxy that names nobody behind it, makes no mark.
- A mark that more than four other members have counts for nothing. That covers a school, a mobile network and a proxy that hides everybody. Accounts that wait or are banned are not among those members, so new accounts cannot wear a mark out.
- Marks go 30 days after they were last seen, or with the account, and all at once when the check is turned off.
- The marks of a ban stay until 30 days after it, also when the account is deleted, by an admin or because a trial ran out. They then no longer name a device. Lifting the ban ends its part, and deletes them when the account is gone.
- No route, log line or debug report has them.

Moderators read "may be somebody who was banned", and not who.
We thought about showing the name and decided against it.
The mark says that two accounts share a home or a phone, and no more.
With a name beside it, a brother or a classmate is accused of being a certain person, by people who know that person.
Whoever wants to know can ask.

The person who waits is told the same as anybody else who waits for approval.
In a Space that asks approval of nobody else, somebody who tries a second time from elsewhere can still work it out.
The sign-up screen says "somebody may have to let you in" to everybody there.

### A known account

A Space copied from Discord or Slack can ask new people to link the account they had there.
Who may take over a copied person is decided by the rule of migration 0426 and nowhere else, and a held account takes over nobody until it is in.
Whoever has no such account waits for approval.
One account of the old place lets in one person: the link is looked at again when the last step ends, and an account that somebody came in with does not count for anybody else.
A ban on somebody who had linked theirs outlives their account, also when they were never let in, and shows among the removed until it is lifted.
Lifting it deletes the ids that were kept for it once the account is gone; an account that is still there keeps what it linked.
An account that waits may link somebody and let go of them again.
The server remembers whom, until the account is let in or 30 days are over, and a ban in that time covers them too.

### A proven mail address

Off by default, and there only when the operator has set up a mail server.
The address is used to send one mail and is then forgotten.
What stays is a keyed hash, so that one address makes one account and a ban covers it.
Case is ignored, and so is everything after a plus sign; for Gmail the dots are too.
The hash goes with the account, but the one of somebody banned stays until 30 days after the ban.
While a deleted account still has a hash or marks from its ban, the ban shows among the removed, so that somebody can lift it.
Turning the check off deletes every hash at once, those of banned people included.

Nothing answers whether an address is known.
A known address gets a mail that says so instead of a code, the answer on the screen is the same, and the mail is sent in the background so the time it takes tells nothing either.
The limits are counted per account, per network, per address and for the whole server.
So nobody can be flooded with our mails, and nobody can use up the mails of a stranger's address or the hour of the server from one place.
The network is kept as a keyed hash for a day.

Mail goes out through lettre with only its SMTP part, over the TLS we already ship.

## What can still be got around

None of this stops somebody who tries hard, and the app must not promise that.

- A new install or a private window together with another network leaves no known mark.
- Accounts made and let in beforehand from one address wear out that address: five are enough.
- A throwaway mailbox, or a domain of one's own, makes any number of addresses.
- A big shared network counts for nothing, on purpose.
- Marks exist from the next sign-in after the check is turned on, so somebody banned before that has none.
- Whoever deletes their account before they are banned leaves no mark and no address: only a ban makes them outlive the account.
- Several networks together can still use up the mails of an address or of the server.
- Whoever has the database and the data key can try out every IPv4 address against a mark.

## Later

`returning` starts as `off`, because no released app can let anybody in yet.
Once an app with the waiting list has been out for a while, a migration of its own makes it `auto` where nobody has chosen:

```sql
UPDATE space_settings
   SET join_returning = 'auto', join_checks_since = CAST(unixepoch('subsec') * 1000 AS INTEGER)
 WHERE join_checks_since IS NULL;
```

It covers new Spaces too, since their settings row comes from the migrations.
It starts the clock of those Spaces as well, since by then their moderators can see who waits.

## Not done

- No outright block by address or device.
- No list of throwaway mail domains: it would be out of date from the first day.
- No address is kept for news, password resets or anything else.
