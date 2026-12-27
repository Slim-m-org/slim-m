<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0170 - Debug reports that can be replayed, and a permission to read them

Status: accepted
Date: 2026-12-27
Extends: the debug log feature (`/debug-logs`, migration 0182)

## The ask

The owner wants the test lab to take real people's bug reports from "Send debug log" and turn them into replays.
A report held the log, a note, the version and the platform, with times of day only and nothing about what was done before the fault.
Reading them needed Manage server.

## The decision

- A new permission bit `READ_DEBUG_LOGS` (`1 << 23`), named `read_debug_logs`, held by nobody by default.
  It lists and reads debug logs and does nothing else; deleting stays with Manage server.
  A triage bot holds a role with this bit alone.
  No trial account may hold it.
- The log text starts with a short report block: date, time and time zone, app version, system, window size, call state and whether the last run ended while on screen; a crash out of focus is not told apart from a quit.
- The log itself records steps under the `step` tag: screens as route patterns, call changes, connection changes, and requests that change something as method and path with every id left out.
  Never what was written, never a name, never an address.
- Everything travels inside the log text, so there is no new field on the wire.
  A new app works with an old server, and an old app with a new one.
- The send sheet says what goes and who reads it, and asks "What happened?".

## Not done

- No answer back to the sender from the server ("fixed in 0.171").
  An admin or a bot can send a direct message by hand.
- A crash is noticed only when the app was on screen when it ended, so a crash in the background is missed.
  That is the price of not calling every phone app the system reclaimed a crash.
