<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0181 - One short list of Space settings, with tabs inside a page

Status: accepted
Date: 2026-12-30
Changes where things stand in decisions 0061, 0108 and 0173, and keeps the container system of 0013.

## The ask

Space settings had grown to more than twenty entries under five headings.
Related things stood apart, such as invites and who may join, and some names described the machinery and not what people look for.

## The list

| Heading | Pages, with their tabs |
| --- | --- |
| Space | Name and look; Emoji and sounds (Emoji, Sounds); Messages and files; Calls; Modules and bots (Modules, Bots, Webhooks) |
| People | Joining and invites (Joining, Invites, Welcome); Members (Members, Removed, Signing in); Roles and permissions (Roles, Channels); Reports (Open, History) |
| Server | Storage; Server health; Import and export; Hosting (only where somebody else hosts the Space); Audit and analytics (Audit log, Analytics) |

A number stands beside an entry only when somebody has something to do there: open reports, people who wait, server alerts and module updates.
The number of module updates needs the catalogue, so it shows only after the list of modules was opened once.

## Tabs

- A page is one entry with up to three tabs, and each tab is a `SettingsPane` with its own right, search words and address.
- Nobody sees an empty page or a tab that would answer with an error.
  A page with one visible tab shows no tab strip, and a page without one is not in the list.
- The strip is the same at every width, stays put while the content scrolls, and moves with the arrow keys.
- A long part of a page opens as a page of its own inside it, with a way back: Logs and Technical details in Server health, the import in Import and export.

## One look

- A first card stands 16 px under the title or the tabs, and a first section title 28 px, on every page.
  `ui_snapshot_space_panes_test.dart` measures it on every tab.
- Buttons for the whole page stand in the title bar, at the right.
  A create button is a plus on a phone, because most titles leave no room for words there.
- A search field above a list is the same quiet field on every page (`SettingsFilterField`).
- A page waits and fails in one place: where its first card stands, in the middle (`AppAsyncView.fromTop`).
- The content scrolls to the edge of the window, and the last row keeps its distance as scroll padding.
- Rarely used options are one closed row (`SettingsDisclosure`) that says what is chosen inside and opens for a search.
  A part that this server cannot do is such a row with the reason, so what was left on can still be switched off.
- A list of people who wait above the settings of its page starts with five, or a crowd would push the switch that stops it out of reach.

## Addresses

`/settings/space?pane=<tab>`, and `&page=<inner page>` for a page inside it.
The ids are in `client/packages/app/lib/src/routing/space_panes.dart`.
Every earlier path and pane id still leads to the new place, because messages, older links and notifications hold them.
Search finds a setting by its old name as well as its new one.

## Who may see what

Nothing here changes a right.
Each tab asks for the same permission as the pane it came from, and `space_settings_pages_test.dart` goes through every permission alone.
The switch "Members can invite" stands in Joining, beside who may join.
Where it is on, everybody who has a page here also has the Invites tab, so nobody loses the list of their own invites by getting a right.
Where it is off, the tab is for whoever may create invites.
Whoever may only manage channels had an entry to Space settings with nothing behind it, and no longer has it.

## Two choices that misled

- The retention choice read like an amount to delete.
  It is "Keep messages: Forever, 1 year, 90 days, 30 days".
- The photo choice read like a quality.
  It is "Remove from photos: Nothing, Location, Everything".
