<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0145 - Canvas frames: a titled box that holds other objects

Status: accepted
Date: 2026-12-01
Extends: 0004, 0072, 0080, 0137

## The ask

The coding agent in #bug-reports, 2026-11-27: "To make columns I put big tinted notes behind the cards. Moving one of those containers leaves everything inside it behind, because nothing links them."
Nick, 2026-12-01: membership is stored, frames nest ("I like not setting limitations for no reason"), deleting a frame deletes its contents as one undo step, and a separate action removes only the frame.

## Decision

A frame is a new object kind, `frame`: a titled rectangle that is always painted below every object that is not a frame.
Its props are `title` (one line, at most 120 characters), and an optional `fill` and `fill_opacity` read like a note's.
It is a plain box on the board, so the board rule from 0080 holds for it like any other object.

### Membership is a prop on the member

An object sits in a frame when its `props.frame_id` names that frame.
Absent or `null` means no frame, and an id that names an erased or missing frame also means no frame, so restoring the frame brings its members back with no extra write.
Any kind but an edge can be a member.
A connection follows its ends and is never one.

Membership is a prop rather than a column because the op log already carries an `edit` to every viewer, so a drop reaches every client, old ones included, with no new op field, no new event and no schema change on the wire.
The server derives `canvas_frame_members` (migration 0227) from the props on place and edit, only so a drop can walk a frame's ancestors and count its subtree by index.
The props stay the source of truth, and an export copy rewrites `frame_id` to the copies.

A drop is an `edit` of `{frame_id}`, and a drag out is `null`.
Ink, a stamp and a module tile accept an edit of `frame_id` alone.
A text box keeps its frame through a wholesale replace unless the edit names one.

### Limits

- A frame cannot sit inside itself or inside anything it holds: 400.
- Frames nest at most 8 deep, outermost included: 400.
- The outermost frame holds at most 198 objects below it, nested ones included, so one move fits an `ops/batch` of 200 (the frame, its members, and its own `frame_id` edit): 400.
- A `frame_id` that is not a UUID or names a non-frame is 400, and one naming no live object of the channel is 404.
- The client mirrors all three before it offers a drop, so a refused drop is never sent.

### A frame move is a batch of ordinary moves

The server does not expand a frame move.
The client sends the frame's `move` and one `move` per object below it in one `ops/batch`, plus an `edit` when the frame itself changes frame.
That is one transaction, one undo step, and the same ops every viewer and every HTTP client already follows.
A server-side expansion would have needed a new op shape that older clients could not read, and an API client would have to learn it too.
The cost is that a bot moving a frame must send the batch itself, which `docs/bots/building-bots.md` says.

A frame moves only when every object below it is movable by the person: not locked, and theirs unless they hold `MANAGE_CANVAS`.
Otherwise a drag says why it stays put.

### Delete, remove and copy

- Delete on a frame deletes it and everything below it, as one undo step.
  Undo places the rows again, outermost frame first, with each `frame_id` following the id its frame was placed under.
- Remove frame deletes only the frame.
  One batch edits each direct member into the frame around it (or out of every frame) and removes the frame, and undo restores the frame and edits them back.
- An export to another canvas copies frames with their members and keeps the nesting.
- The canvas has no copy, paste or duplicate for objects yet, so there is none to teach frames.
  When one lands it must carry everything below a frame under fresh ids, the way export does.

### Stacking

A frame paints below every non-frame object whatever its `z_index`, and an inner frame above the one it sits in.
Reordering a frame moves it among the frames only.
This keeps "a frame is behind what it holds" true without a rule about which objects overlap which.

### The surfaces

The Frame tool (F) drags out a box, selects it and opens its title in place.
A frame is grabbed by its title strip or its border, so a drag across its body still draws and picks objects inside it.
Double click or a second tap on the title, Enter, and Rename frame in the menu edit the title.
A dragged object outlines the frame it would land in, by its centre and the innermost frame that may hold it.
The tool is offered when `/version` has `canvas_frames`.
The object menu adds Rename frame and Remove frame and says "Delete with contents" for a frame, as the one object menu (desktop-vs-mobile rule 1).
