<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0117 - On Windows, viewers' marks on a shared window reach the sharer's screen

Status: accepted, 2026-11-13 (built; verified on the Windows VM, see "Checked").
Amends [0096](0096-screen-overlay.md), "What it covers", for Windows only.

## Decision

Owner, 2026-11-12: a Windows sharer shared a window and viewers' marks never reached them, because 0096 opens the overlay for whole-screen shares only.

On Windows a window share now opens the same click-through overlay, over the shared window instead of a monitor.
Linux, and every other platform, keep 0096: a window share does not open the overlay there, and the marks show on the sharer's in-app preview.

- The window share's source id is the window handle the capturer uses, so Dart sends it with `show` (`window`) and the runner reads the rectangle itself.
- The rectangle is the window's visible frame (`DWMWA_EXTENDED_FRAME_BOUNDS`, falling back to `GetWindowRect`), which is what the capturer captures, so a mark lands on the same pixels a viewer sees.
- The runner follows the window with `SetWinEventHook` on the window's own thread: `EVENT_OBJECT_LOCATIONCHANGE` for moves and resizes, show, hide and destroy, and the system minimize pair.
  A resize rebuilds the overlay's surface at the new size and repaints; a plain move only repositions it.
  While the window is minimized, hidden or gone the overlay is hidden, and it comes back when the window does.
- Marks stay normalised to the shared thing, so nothing in the viewer, the relay or the fade changes.
  The consent frame's width over height follows the captured frame for a followed window, since the overlay is as large as the window and the captured frame is the window; a resize is announced like a first frame is.
- Changing the share from a window to a screen, or back, moves the overlay without ending consent.
- It is excluded from capture like the screen overlay, so it never lands in the share.
- A game in exclusive fullscreen cannot be shared as a window, so it is unaffected.

## Applications, covered windows and a changing shape (2026-12-23)

Users reported that drawing did not work when they shared an application.
Application shares came to Windows after this decision, and the overlay knew only a screen or a window, so an application got consent and no overlay, with a toast that said "on your screen".

- An application share (source id `app:<pid>`) now opens the overlay too, sent with `show` as `application`.
  The runner covers the box around the windows the share paints, chosen by the same rules as the flutter_webrtc fork (`application_windows.cc`) and libwebrtc's window list.
  A picture smaller than 320 x 180 is sent with bars, and the overlay covers the bars too.
  The two sets of rules have to stay the same; the fork reporting its own canvas would remove the copy.
- While a mark shows, the runner looks every 100 ms where the share is and what is in front of it.
  A mark is not painted where another window covers the shared one.
  See-through layers, such as a game overlay, and the shared program's own menus and dialogs do not count as cover.
  Windows that draw without a redirection bitmap (`WS_EX_NOREDIRECTIONBITMAP`) count as see-through as well, because newer overlays are made that way.
  Some ordinary programs use that style too, and over those a mark can show on top.
  A window on another virtual desktop hides the overlay.
- A shared window that is itself always on top can come to lie above the overlay.
  The same look every 100 ms notices it and raises the overlay again, without moving it or taking focus, at most once a second, so two windows that both want to be on top do not fight.
- The captured size is read again when the sender's stats show another shape, on every platform.
  Before, it was read once at the start, so marks missed their spot after a window was resized or a phone was turned.
  A read that does not answer is given up on after five seconds, and every way a share or its call can end stops the reading.
- An iPhone broadcast hands over its frames as the screen stores them, with a rotation beside them, and the renderer reports the two apart.
  The captured size therefore swaps its sides at 90 and 270 degrees.
  This comes from reading the flutter_webrtc fork's broadcast reader and iOS renderer; a real iPhone has not been tried.
  Not known either is whether the sender's stats change shape when the phone is turned during a share; if they do not, the new shape is not noticed.
- Where no overlay opens, the toast says "Viewers can draw. Look in slim-m to see their marks.", once per share.
  It speaks again only when that answer changes, such as an overlay lost to a monitor change; a changed quality restarts the share without repeating it.
  The sharer's own share opened full screen shows the marks as well.

## Not done

- Linux and macOS: no window rectangle is reported by the portal or the capturer there.
