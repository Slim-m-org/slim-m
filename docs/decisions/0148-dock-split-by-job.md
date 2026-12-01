<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0148 - Split the desktop dock by job

Status: accepted
Date: 2026-12-01
Amends: 0047 (points 1 and 2, at and above `kCompactWidth`)

## The ask

Nick, 2026-12-01, choosing option 1 of the dock review: the desktop dock held canvas tools, undo and redo, the canvas overflow, the call controls, a second More menu and Leave in one strip.
With a call and the canvas open that was 18 to 23 targets, two different More menus side by side, and at 1280 with the member list it stacked into two rows.

## Decision

At and above `kCompactWidth` (600, window width, never platform) each job gets its own surface.
Below it nothing changes: the phone dock of 0047 point 11 and its 2026-10-02 amendment stays as it is.

| Job | Where | What is in it |
| --- | --- | --- |
| The call | the bottom pill | mic and its caret, deafen, camera and its caret, share and its caret, More, Leave last |
| The drawing tools | a vertical card on the board's left edge | pan, pen, eraser, then note, text, shape, frame, connect and stamp where the server offers them |
| Editing and the canvas | the canvas header | undo, redo, the canvas overflow, then the canvas toggle, then who is here, chat, Join call and the member toggle |

### The pill is the call and nothing else

`CanvasCallDock` draws the same pill the call stage draws, with the same carets and the same Leave, so opening the canvas changes nothing about it: same width, same place.
Leave stays last after its divider with the 2px danger outline (0047 point 2, amended 2026-11-01).
Carets on controls with options stay visible at pointer width, and the canvas toggle is no longer in the pill, so the pill holds the nine call targets and nothing that edits.
On the call stage the canvas toggle stays an optional item in More until pinned, as 0047 point 4 has it.

The pill on the canvas and the pill on the stage hold the same controls, More and its pins included: soundboard, transcript, the lounge music button, switch camera and every pinned item, inline or in More as the person chose.
More exists whenever it has an item, so with none of those it is absent, and on the stage the canvas toggle alone keeps it there.
The canvas toggle is the one exception: while the canvas is open it lives in the header, so a toggle pinned inline on the stage is not drawn in the canvas pill.
`canvas_pill_matches_stage_test.dart` holds this.

The first-call hints (which microphone opened, how to reach share options on a phone) take a row above the dock card instead of floating over it, so the call stage and the canvas reserve the room and the bubble never covers a tile or its name label.

### The tool card

The card floats over the board's left edge, `AppSpacing.s12` in, centred in the room between the top-left chips and the pill.
It does not take the board's fitted area: like the zoom chip it is an overlay, and a tile panned under it is hidden the way it is under any overlay.
A window too short to hold it scrolls the card, and the card never reaches the pill.
The card absorbs a right-click on its background and lets a primary drag through, as `FloatingDockCard` does.

Tool options (pen colour and size, shape kind, note style, connection style, the stamp picker) keep the controls-with-options rule: the selected tool shows a chevron tab on the card's right edge, a long press or right click opens the same menu, and the menu opens as a flyout to the right of the tab, never over the card.
The tab sits in the card's right padding and every row keeps its room, so a tool gaining or losing options never moves the others.
Menu placement is desktop-vs-mobile rule 2 (a dropdown anchored to a control that stays on screen); below `kCompactWidth` it is still a sheet.
Keyboard shortcuts are unchanged.

### The header

Undo, redo and the canvas overflow open under their buttons, as they already do on a phone (0047 point 11, amended 2026-10-02).
The canvas toggle follows them as the one canvas button of 0047 point 4, so it is in the same place whether or not a call is up.
The facepile stays in the header beside them; below a 640dp pane it moves to the board's top-left readout, which it already used when there is no header, and below 520dp the header drops the call's count and timer so its actions keep their room.

### Canvas without a call

The card and the header actions, and no bottom pill.
The pill's only content is the call, so with no call there is nothing to put in it, and an empty pill would only cover the board.
One rule covers every case: a surface exists when its job does.

### Fullscreen and a short window

Fullscreen drops the header, so its actions float in a small card at the top right, with Exit fullscreen where the canvas toggle is.
The tool card stays; the pill folds behind its handle as before (0047, `DockCollapse`).
A window shorter than `kShortHeight` also drops the header, and gets the same corner card beside the member toggle.

## Consequences

- No canvas control is in the call pill, so a call control never moves when the canvas opens or closes.
- One More menu per surface: the pill's (call), the header's (canvas).
- `canvas_call_dock.dart` loses its one-row, two-row and stacked layouts and the width thresholds that chose between them.
- The e2e harness finds the tools by label as before; it now keeps its tap points right of the card, and closes the canvas from the header button.
- 0047 points 1 and 2 hold below `kCompactWidth` only.
