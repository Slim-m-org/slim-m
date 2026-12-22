<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0147 - A server-side picture of a board, drawn as SVG in Rust with PNG on request

Status: accepted
Date: 2026-12-01
Extends: 0139 (the board routes and their `canvas_off` gate), 0080 (the board that bounds every object)

## The ask

An agent that talks to slim-m over HTTP cannot see a board.
It reads coordinates and has to guess how a layout looks, so it overlaps notes and leaves labels unreadable.
The card asked for a render route an agent can call.
The owner chose on 2026-12-01: SVG generated in Rust from the stored objects, with PNG through resvg on request, inside the single server binary.
It is a layout aid for HTTP agents, not a pixel-perfect screenshot.

## What exists today

Checked against `origin/main` at 6aa6db0cb.

- `canvas_export` does not render; it copies a board into a new channel (0139).
- The app paints a board with Flutter painters (`canvas_object_painter.dart`, `canvas_edge_painter.dart`) and lays note text out with `TextPainter`.
  Nothing on the server knows how to draw.
- The server already decodes pictures with the `image` crate, derives bounded previews of attachments (`media/preview.rs`, with its own memory gate) and builds as a static musl binary on distroless, with no fonts and no shell.

## Decision in short

- `GET /channels/{channelId}/canvas/render?min_x&min_y&max_x&max_y&scale&format=png|svg`, the same gate as every board read: `VIEW_CHANNEL`, `canvas_off` on a closed board.
- The SVG is built in `canvas_render/` from the stored objects, in world units, with the app's light-theme colours and the app's note sizing rule.
  `format=png` rasterises that SVG with resvg in the same process.
- One font, IBM Plex Sans Regular (the app's own, SIL OFL 1.1, licence kept beside it), compiled in with `include_bytes!`.
  The SVG names the family and embeds nothing else, so a viewer without the font falls back to its own and the layout, which the server has already wrapped line by line, holds.
- It is a layout picture.
  The fidelity statement is below and is repeated in the API description.

## Alternatives

| Option | Verdict | Why |
| --- | --- | --- |
| SVG from Rust, PNG with resvg | **Chosen** | Pure Rust, so the static musl binary and distroless image stay as they are. SVG is cheap and PNG costs one more encoder. No new process. |
| PNG straight from tiny-skia | Declined | Same fidelity limits and a hand-wired text shaper, and it loses the SVG output agents can read as text. resvg is that, already built. |
| The Flutter painters headless in a sidecar | Declined | Best fidelity, but a Flutter engine is 150 to 400 MB resident, adds hundreds of MB to an image, needs a new service with a health check and a memory cgroup, and breaks the single static binary and distroless shape. |
| The client renders on demand and uploads | Declined | An HTTP-only agent has no connected app, so nothing renders when it asks, and the output would come from a client the server cannot trust. |

## Fidelity

What it draws: notes (fill, border, text wrapped by the app's size rule, markdown reduced to plain text), text boxes, pen strokes, shapes, connections with arrowheads and labels, pictures, frames (under everything else, outer first), and a labelled box for module tiles, board stamps and any kind it does not know.
What it leaves out: the grid and cursors, custom inline emoji and colour emoji, checkbox glyphs (a task box is the characters `[ ]` and `[x]`), kerning, bold and headings, and any glyph IBM Plex lacks, which draws as nothing.
Text is wrapped with the font's advance widths, so a line breaks where the app's would give or take a word.
The picture is for positions, overlaps, labels and routing, not for anti-aliasing parity.
Each drawn object is a `<g data-id data-kind>` in the SVG, so an agent can map a region of the picture back to an object.

## Which region, and how big

- With no region the whole board is drawn.
  A region is all four bounds or none; it is clamped to the board, because nothing can lie outside it (0080), and a region that does not overlap the board is a 400.
  Clamping is stated in `X-Canvas-Region`, so an agent never assumes the whole region it asked for was drawn.
- A region is at most 8192 world units a side, the same ceiling as an object (`MAX_OBJECT_EXTENT`).
- `scale` is 0.1 to 4.
  Left out it is 1, lowered so the output is at most 4 million pixels, which is why the whole board (3840 by 2160 units) comes out at about 0.69.
  Given, it is a 400 when the output would be larger: an explicit number is never quietly changed.
- At most 5000 objects are drawn, the topmost first (highest in the stack, then newest), and `X-Canvas-Truncated: true` says some were left out.
  Strokes are thinned to 4000 points each.
- Edges whose far end lies outside the region are still drawn when their route reaches it; up to 500 such off-region ends are looked up.

## Load and safety

- Pictures are our own attachments by id, resolved through the existing preview machinery (so decode memory is already gated), and only when the viewer could fetch the attachment themselves, the rule `GET /attachments/{id}` applies.
  Anything else on a board is a box.
  No URL in a prop is ever fetched, and the SVG parser is configured to refuse a file path, so there is no SSRF and no local file read.
  A preview is at most 1.5 MB and 4096 pixels a side, checked from its header before it is embedded.
- A render has two seconds, on the blocking pool.
  Past it the answer is `503` with `code: canvas_render_timeout`.
  The job polls its own deadline and a stop flag while it writes, so it ends at its next check and gives its slot back; the rasteriser draws the top-level objects one at a time and checks the same stop signal between them, so no single object overruns the deadline by more than its own cost, which its share of the pixel pool caps.
  The PNG is written with fast compression: at the usual level a photo over the whole board took longer to compress than to draw and missed the two seconds.
- One render has a work budget, whatever the board holds: 6000 text lines, 120000 characters of text, 300000 stroke points, 73 million weighted pixels (the box for fills; ink for strokes, outlines and edges at 20 times, since thin lines measured about that much slower per pixel than a flat fill; a picture's covered area at 16 times plus what it decodes to; edges are charged too) and 8 MiB of SVG, which is also the most the rasteriser is handed.
  Past it the rest is drawn as a box or left out and `X-Canvas-Truncated: true` is set.
  The pixel pool fits one picture over the largest output (64 million) with the decode of a preview or a 4K original, so a map or photo under the whole board is drawn.
  Text is wrapped in one pass with a running width and only as far as its box allows, objects and lines outside the region are not written, and the markdown reduction looks a bounded distance for what closes a mark, so no 4 KiB prop costs more than its length.
- At most two renders run in the whole process; a third is `503` with `code: canvas_render_busy`.
- A per-account rate class, twenty at once then twenty a minute.
- The SVG is built with every text and attribute escaped and no raw markup from a prop.
- `ETag` is the board's canvas `seq` plus a hash of the request and the renderer version, so a repeat with `If-None-Match` is a `304` that costs no slot.
  `Cache-Control: private, max-age=0, must-revalidate`.

## What it costs

resvg adds `usvg`, `tiny-skia`, `fontdb` and the font stack, all pure Rust and permissively licensed; `cargo deny check licenses` passes with no new allowance.
The bundled font is 200 KB.
The binary size measured with and without it is in the pull request.

## Consequences

- A second renderer exists beside the Dart painters.
  It shares constants by copy (colours, note padding and size rule), so a change to the app's note look needs the same change in `canvas_render/`.
  It is deliberately not held to pixel parity, which is why no golden test compares the two.
- Bots can iterate on a layout: place, render, look, move.
  `docs/bots/building-bots.md` has a "Seeing the board" section.
- Later, if wanted: a `theme=` parameter for the dark theme, `ids=` to draw chosen objects, and an advertised capability.
