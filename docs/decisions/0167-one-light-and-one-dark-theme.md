<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0167 - One light and one dark theme, and a picture belongs to its theme

Status: accepted, 2026-12-26; Appearance amended the same day, see the end.
Changes [0104](0104-personal-background-picture.md), [0106](0106-space-theme-store.md) and [0122](0122-theme-gallery.md).

## The question

The owner found the theme screens messy, mostly the settings part, and asked for ten good themes made by slim-m.
Three things made them messy.
System was a theme among the themes, so nobody could have a dark theme of their own by night and a light one by day.
A background picture was a setting beside the theme, so one could cover the other and nobody could say which.
Appearance held the controls of both.

## Decision

### Mode first, then two themes

Light, Dark or System is the first row of Appearance.
A device keeps one light and one dark theme, and Mode says which one shows.
Picking a theme fills the place of its own kind.
Light and Dark move along with the pick, System stays System, and a theme that waits for the device to change says so.
The choice is one stored value, `theme_selection`, holding both themes with their files, so a theme somebody uses stays when it is removed from the Space.

The Space default is followed until somebody picks anything.
Afterwards a switch at the top of From this Space brings it back.

### A picture is part of a theme

Own themes have a picture, set in the editor: how much of it shows in the chat, how much in the side panels, how far it fades towards new messages, and behind More the blur and the vignette.
The strengths are shown as how much picture is left, and stop where text would become hard to read (0104).
The editor's preview stays in view beside them and shows a side panel and four messages, so both can be judged from top to bottom.
There is no background setting any more.
The picture of an own theme stays on the device and only leaves it when the person shares the theme or saves it as a file.

A background somebody had set before is moved once into an own theme that looks the same.
Every Space on the device does that by itself, one after another, and stores its choice at once, so deleting the theme in one Space leaves the others as they are.
Only accounts the device had at the first start of this version do so, each once, including one that is signed out then and comes back later; a Space joined afterwards starts with its own default.
The old picture file is never deleted, because an older version of the app would still look for it.
Under System it goes into a light and a dark one.
The old values stay stored, so an older version still finds them.

### The ten themes ship with the app

They are assets, so they work in every Space, offline and with older servers, and nobody can remove them.
Nothing of them is read before a screen shows them, and tiles read the small preview only.
"About this picture" in a tile's menu names the photographer, the licence and the page it is from.

An admin makes one the Space default in one step.
The server only knows shared themes, so the app shares a copy for it, under the author slim-m.
That copy takes one of the Space's 50 places and one of the admin's five.
A server too old for the picture's position and fade gets the copy without them, and the admin is told once.
It shows on the theme's own tile and never a second time, and it is taken away when another default replaces it.

### See it in the app

The page can show the whole app in a theme before it is used.
The app is laid out above a bar, so the bar covers nothing.
It can be scrolled and not pressed, nothing is stored, and Cancel, Escape, Back, a swipe from the left edge and an answered call all bring the old theme back.

### Halloween is only for whoever used it

The plain themes are Light, Dark, Soft dark, True black, Catppuccin and Forest.
Whoever has ever used Halloween still has it as the last plain theme, webs included, also after choosing another; nobody else sees it.
That it was used is stored in `theme_selection`, and read from the value older versions left behind.

## What was left out

A filter, a search, counts, icons for light and dark on tiles, a picture credit on tiles, and picture controls on Appearance.

## Amendment, 2026-12-26: one bar instead of Mode and three rows

The owner did not understand Mode, because a theme has one look: Light and Dark there chose a theme somebody could not see.
"Make your own" and "All themes" took a row each for one press.

Mode, the two rows under System, "All themes", "Make your own" and the five recent themes are gone from Appearance.
In their place is one bar that scrolls sideways and opens at the theme in use: System, Light, Dark, the slim-m themes, the other plain ones, the person's own and the Space's.
A button beside the pencil, always in view, opens the Themes page, which also shares and imports.
A theme that cannot be used is only on that page.
Somebody who has ever used Halloween has it in the bar too.
A theme that is not saved stays in the bar, with its picture, for as long as the page is open.

System is a tile, half the light and half the dark theme.
It uses the light and the dark theme chosen last, and the line under the preview says so and names both, in two lines at most.
Any other tile is worn at once and ends System, whatever its kind, so no theme waits for the device any more.
A new theme saved in the editor is the exception: under System it takes the place of the one on screen, if it is of the same kind.

A pencil beside the name edits an own theme and starts a copy of any other.
The stored value is the same as before, so whoever followed the system keeps their pair.
The list of recent themes stays stored and is no longer read.

A thread shows the theme's picture like the chat it came from, as a page on a phone and as a pane beside the chat.
