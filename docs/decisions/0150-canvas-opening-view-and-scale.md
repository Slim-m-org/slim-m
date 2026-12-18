<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0150 - Canvas opening view and sense of scale

Status: accepted
Date: 2026-12-18

## The ask

The owner, 2026-11-27, on a board opened from an iPhone:

> perhaps it's because we dont offer a sense of scale or start in zoomed in enough that people start out with huge notes and diagrams without knowing it and it makes a huge 4k grid feel like a small paper

> maybe if we start the canvas zoomed in to a certain scale people would only zoom out later and build things around their current size which if they are like ant scale, they have an elephant sized scale of canvas left

He then asked for the call on what "100%" should mean to be made for the project.

## Decision

- "100%" keeps meaning the shared area fitted (`canvasSharedArea`, `sharedFitZoom`).
  Follow, summon, the Shared view button, Fit, Recenter, the default tile layout and the follow fallback all stay on the shared area.
  Decision 0073's invariant holds: every viewer is shown the same world rectangle, fitted to their own screen.
- The opening view changes, and it is a world rectangle too, so every viewer still gets the same framing:
  - An empty board opens on the middle quarter of the shared area, 960 by 540 world units centred on the shared area's centre.
    The zoom pill reads about 200 percent.
  - A board with content opens on its content bounds plus padding, held between the shared area (100 percent) and that quarter view (200 percent).
    The frame is set at most once per open canvas, when the whole board has loaded or when paging has given up and what loaded is all there is, and only while the viewer has not moved.
    A resync, a retry, or the viewer's first stroke, placement, note edit, pan or zoom ends it; nothing reframes the view afterwards.
  - A device that joins the channel's call after the canvas opened, or whose participant list arrives late, moves to the shared area at once if it is still on the opening view, since its camera tiles start there.
  - The session view memory (`CanvasViewMemory`) still wins when the viewer moved in this session.
    A viewer who chose Fit is refitted on reopening; one who never moved gets the opening view again.
  A shared-area fit the engine chose (opening in a call, or a call starting) is not a choice and is not remembered until the viewer acts.
- A tapped note, shape or frame takes a default width of about 170 logical px on screen, converted to world units by the current zoom, never past the old world default and never under a third of it.
  Dragged sizes are unchanged and nothing already on a board is rescaled.
  A draft note fixes its size when it opens; the saved note is exactly that size, and placing a note never moves the camera.
  A note too small on screen to type into (under body text) is edited in a field drawn up to twice as large over it, anchored at its top left; the note's geometry and the shared camera do not change.
- Sense of scale:
  - Past 100 percent the shared area's outline is drawn thinly in `borderStrong`.
    The board's own edge, drawn with the clip, is always shown.
  - At or above `kCompactWidth` a 160 by 90 overview sits in the bottom right corner, above the dock: the board, the shared area, the bounds of the content and the current view.
    Tapping or dragging on it pans there.
    It is absent below `kCompactWidth`, where the pane has no corner to spare (desktop-vs-mobile rule 6, a quiet status-like overlay, sized by width and not platform).
- Phones: the zoom floor on a portrait pane is the contain fit, so the whole board can be seen letterboxed.
  A landscape pane keeps the cover floor, so it never shows past an edge.
  The view-relative note size stays at the world default at that zoom, so a note is still a small, legible 30 to 50 px chip on a full-board view.

## What this amends

- [0073](0073-shared-canvas-board.md): "opening a canvas, ... show the shared area at the old fit zoom" no longer holds for opening, which is the quarter view or the content frame.
  Every other use of the shared area is unchanged.
- [0094](0094-canvas-mouse-controls-and-zoom-bounds.md): "the zoom floor is the cover" holds on a landscape pane only.
  On a portrait pane the floor is the contain fit, and a pane far taller than 16:9 no longer opens at the floor.

## Why

Opening at the shared area, with a default note 330 world units wide, made a first note look small against a board that was in fact huge, and people built at that size.
Opening closer and sizing new things to the view makes the first things small on the board, and the extent cues show how much is left.
Keeping 100 percent as the shared area keeps the one framing every viewer agrees on.
