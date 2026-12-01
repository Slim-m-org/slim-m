<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0144 - `CHANGE_NICKNAME`: set your own space nickname

Status: accepted
Date: 2026-12-01
Extends: 0055 (member nicknames)

## The ask

A coding agent in #bug-reports, prioritised by the owner: `PUT /members/{own id}/nickname` needs KICK_MEMBERS even for yourself.
A `PUT /me/nickname` gated on its own permission, like Discord's Change Nickname, would let people set a per-space name.

## The decision

- A new permission bit `CHANGE_NICKNAME` (`1 << 22`), named `change_nickname`, held by `@everyone` by default.
- Migration 0225 grants it to the `@everyone` role of every existing Space, so nobody loses a right they had implicitly.
- `PUT` and `DELETE /me/nickname` set and clear your own nickname.
  The existing `PUT`/`DELETE /members/{id}/nickname` accepts your own id under the same rule.
- Naming someone else is unchanged: KICK_MEMBERS, the no-escalation rule and the role ladder.
- A change to your own name is not a moderation act, so it is not written to the moderation history.
  The row still records who set it.
- A timed-out member, or one still behind the join gate, cannot change their nickname.
- A Space turns it off for a role or for `@everyone` like any other bit.

## Client

The role editor lists "Change nickname".
Your own member card offers "Change nickname" only while you hold the bit, in the same sheet that renaming someone else uses (a bottom sheet on a phone, a dialog on a desktop, rule 4 of the desktop-vs-mobile guide).
