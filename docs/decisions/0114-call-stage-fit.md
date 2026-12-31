# 0114 - The call stage fits the box

Status: accepted (the owner chose "Design D", fit to the box, bento style, from mockups)
Date: 2026-11-11
Amends: 0047 (the call dock; the stage above it)

## Context

The call's lounge view was a scrolling grid of people capped at 720px, or one share stage over a 128px filmstrip.
Order was join order, so a camera turned on by the tenth person sat past the end of the filmstrip and was clipped.
Several shares were an even grid that left most of the room empty.

The owner's words:

- "clean up the voice lounge view, It should scale better, depending on X amount of users, if someone turns on a camera with 10 people in a call, we dont see them if they are at the end, if 6 people are screensharing can we have a better gridding"
- "if we have 1 screenshare it should take up the entire top bit of space ... if there are 2 screenshares it should halve its size and make room for the other"
- "i dont like the black bars, we dont need to stretch beyond aspect ratio"
- then "bento box style": try layouts and keep the one that fills the box best.

Full-screen focus mode is not part of this change.

## Decision

The stage is one box (the pane minus the header, the banners and the dock clearance, full width).
`fitStage` in `client/packages/app/lib/src/features/voice/layout/stage_fit.dart` is a pure function that returns one rect per tile; `CallStageFitView` places them and animates rect changes.
The filmstrip, the capped grid and the share grid are gone.
Phone and desktop run the same code, because layout responds to width only (`docs/design/desktop-vs-mobile.md`).

### Order

By kind, never by who is talking, so nothing moves on speech: shares, then cameras, then audio-only people.
A camera turning on moves that person into the camera tier at once, so it is never hidden at the end.
The pinned item comes first: the share the viewer pinned (`shareWatchProvider`), else the newest share, else the first camera.
The viewer's own share only takes the pin when nothing else is shared.

### Candidates and scoring

Each candidate is laid out in the box and the one covering the most of it wins; ties (within half a percent) go to fewer rows.
A candidate where the pinned item is not the largest loses to one where it is, and so does one with a tile narrower than 108px, whenever a roomier one exists.

- Justified rows over every row count (the Flickr linear-partition idea), which also covers even grids of one aspect.
- Even grids over every column count.
- Pinned on top with justified rows below, the pinned height searched.
- Pinned at the left with justified rows at its right.
- Bento: pinned top-left, two items stacked at its right with their heights summing to the pinned height, the rest in rows below; the pinned height is solved so the block is exactly the box width, and limited by the height otherwise, so it scales down uniformly.

Amended 2026-12-09: with three shares and nothing focused, one share filled almost the whole stage and the other two were thumbnails about 130px wide in a rail at the right edge.
The owner asked "why we not bento boxing 3 streams and only focusing 1, instead of attempting to maximize all 3 windows", and had not focused anything.
The cause: a share is always pinned (the newest remote one when the viewer chose none), and when the stage box is about the aspect of a share plus a thin rail (around 1.9 to 1.95 wide for 16:9) one pinned tile and a rail covered the most, so fill scoring picked it. The same call flipped to a balanced grid just by widening the sidebar.
The rule: unless the viewer focused a share, no share may be smaller than a quarter of the area of the largest share, whenever a layout that satisfies that exists. The default pin still comes first and keeps the largest slot on ties. The quarter keeps the bento (a pinned share with two stacked at half its height) and rejects thumbnail rails. Fill scoring then picks among those layouts.
When the viewer focuses a share (taps it, or picks Focus from its controls), it gets the room and the others may shrink to the rail as before. Tapping the focused share's control returns to the balanced layout.
The floor applies among shares only; cameras and audio-only people keep their rules above.

### Crop and letterbox

A share is sized to its aspect, so it is never cropped and has no black bars.
A camera may be cropped by at most 15% to line a row up with the box width, and never more.
Aspects come from the track when known and fall back to 16:9.

Amended 2026-12-09: every share was laid out as 16:9, so an ultrawide or a tall window sat letterboxed inside its tile, which is the black bars the owner did not want.
The rule: each share tile reports the shape of its decoded frames, and the stage lays that share out at that aspect, local and remote alike.
The aspect is clamped between 9:16 and 32:9 and kept exact, and a shape within 3% of 16:9 snaps to 16:9.
The stored aspect is replaced only when a new one differs from it by more than 2%, so a window being resized or an encoder rescale re-runs the layout only on a real change.
A share that has not decoded a frame yet, and every camera, keep 16:9.
The balanced-shares floor above is unchanged and is measured on areas, so a 32:9 share and two 16:9 shares still get comparable room.

### Audio-only people

On a landscape stage at least 640px wide, up to four of them join the bento as one column at the content's right: 20% of the stage wide (160 to 320px), flush with the content's top, and stretched to its full height when there are several (never taller than 1.25 times their width).
Amended 2026-11-18: before this they always took the strip below, and scoring by fill shrank them to 96px under a share, which the owner read as the bento not having shipped.
Otherwise, with content on stage they take a strip below or a column at the right as uniform tiles 96 to 160px wide, chosen with the content so the whole is the fullest; the strip wins unless the column is 15% better.
On a landscape stage at least 640px wide the widest tiles within 8% of the fullest plan win, as long as the content keeps four fifths of its area.
Amended 2026-11-18: a share with five or more people (a lounge) still shrank everyone to 96px for a few percent of fill; at the 1920 stage they are now 160px, at the 1280 stage 112 to 160px up to eight people.
Two columns of people beside the share were tried for five to eight people and rejected: two 160px columns take a third of a 1280 stage's width, which leaves the share less than half its area, while the wider strip costs it about 14%.
If that leaves no room for tiles at least 96px wide, they collapse to one row of chips ending in "+N".
With nothing else on stage they are a uniform grid over the whole box, with no width cap.
Amended 2026-12-24: two people on a landscape stage at least 640px wide sit side by side, in tiles up to 4:5 tall.
Stacking covered a few percent more, and left a column down the middle of a wide pane with a third of it empty either side.

### One tile per person

A sharer appears once, as their share; a sharer with a camera also has their camera tile, which is a separate feed.
The viewer's own share shows its live preview where it cannot film itself (see 2026-12-29 below), captioned "You are sharing your screen", with a visible Stop sharing button on it.
Amended 2026-11-18: 0.128 to 0.131 replaced that preview with a calm placeholder tile, and the owner asked for the preview back ("can no longer watch my own stream"). The preview still pauses with the window, see `video_pause.dart`.
Amended 2026-12-29: the preview is drawn only where it cannot film itself: when the shared screen or window holds slim-m, a panel says so instead.
Where nobody can tell (GNOME, a region in KDE's chooser, a browser, several monitors on macOS), the panel comes first and "Show preview" shows it for that share.
The shape of the picture never counts as an answer: a region of the app's own monitor can have another monitor's shape.
The rule is `ownSharePreviewProvider`, and it holds for the stage, full screen, the board and a pop-out alike.
Tapping a smaller share pins it.
Amended 2026-12-16: a share starts unwatched unless "Watch screen shares automatically" is on (off by default), and a camera the viewer is not watching follows "Watch cameras automatically" (on by default).
Amended 2026-12-23: an unwatched share or camera takes no tile ("we still waste UI space on them instead of a stream we do want to watch").
It was a grey box in the tile's place; now its person keeps their ordinary tile or chip with a small button for each stream, and the watched streams get the whole stage.
The button says "Watch" (with two streams, "Watch screen" and "Watch camera") under the name, or in the tile's corner when the tile is too short for that line.
On phones and chips, and where no word fits, it is an eye, never the sharing glyph.
Those people come first among the people, and a tap on a crowd's "+N" lists the rest with their buttons.
A chip, and a tile too narrow for two beside its avatar, carries one button for both of a person's streams, which opens the choice.
The viewer's own hidden stream says "Show".
Nothing is subscribed until the button is pressed.
A popped-out share still leaves a card that brings it back, and the canvas keeps its grey box.
A hide is remembered per person and beats the switch; a watch lasts for the rest of the call only.

## Consequences

- Tab order follows the stage order, cameras before audio-only people.
- A leaver's tile disappears at once; the old roster wrap's exit fade is not used here.
- Share dimensions come from the decoded frames; cameras still lay out at 16:9.
