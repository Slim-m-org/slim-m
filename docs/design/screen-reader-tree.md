# The tree a desktop screen reader walks

Flutter sends the platform a tree of semantics nodes.
On Windows and macOS the engine refuses an update as a whole when one node in it has no parent, and keeps the old tree.
The rest of that update is then lost too, not only the stray node.
Linux and the web are more forgiving, so a fault here shows on Windows first.

Two faults of the call page came from this:

- Joining a call: Leave call, Share a screen and the other buttons did not exist for a reader, until the page was built anew.
- Narrator following the mouse over the call's buttons ended the app, inside `HitTestSync` of `flutter_windows.dll`.
  The engine had a node in its list of children that it had already dropped.

## What leaves a node without a parent

An overlay (a menu, a tooltip, a hint) hangs under its anchor's node, and one node keeps one anchor.
When two of them share a node the outer one wins, even while it is closed, and the inner overlay has no parent.
An overlay whose anchor is hidden from semantics has none either.

## The rules

- Use `AppOverlayPortal`, never `OverlayPortal`.
  It gives the anchor a node of its own from the very frame the overlay opens, and leaves a row with a closed menu as one node.
- A `Tooltip` inside such an anchor sits in a `Semantics(container: true)` of its own.
- A page that fades in keeps its semantics from the first frame (`AppFadeIn`), because a hint may open during the fade.
  A page covered by another keeps its fade paused and stays hidden.
- Do not open an overlay from inside an `ExcludeSemantics`.
  `SettingsDetailRow` hides its parts one by one for that reason, and leaves its badge out.

`platformTreeFaults` in the app's test support lists the stray nodes of a tree, and every screen, overlay and tooltip gate asks it.
A new overlay needs a test that asks it on every frame of opening and closing: a single bad frame is enough.

## When this can go

flutter/flutter#192180, #195653 and #197102 describe the engine's side.
flutter/flutter#198220 and #198221 make the engine survive a stray node and were not merged when this was written.
