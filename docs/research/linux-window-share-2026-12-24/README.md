<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# Sharing one window on Linux

Written 2026-12-24 from the current sources: the xdg-desktop-portal ScreenCast interface (version 6), KWin and xdg-desktop-portal-kde master, xdg-desktop-portal-gnome main, Mutter 46.2 to 50, and libwebrtc m150.

## What the portal gives

- `AvailableSourceTypes` is a bit mask: 1 monitor, 2 window, 4 virtual.
  Asking for a type that is not in it ends the session, so a request is masked with it.
- `SelectSources` takes `types`; the portal's own chooser then lists what was asked for.
  libwebrtc's screen capturer asks for monitors only, which is why only whole screens could be shared.
- The `Start` reply names each stream's `source_type` (since version 3).
  `position` is given for monitors only, so nobody can know where a shared window sits.
- `restore_token` with `persist_mode` lets a later request skip the chooser and share the earlier choice again.
  libwebrtc keeps such a token for the life of the process and sends it back.

## What PipeWire delivers for a window

| | KWin | Mutter |
| --- | --- | --- |
| Stream size | the window's frame, without its shadow; a new format on every resize | the monitor's size; the window's own size comes as a crop with every buffer, shadow margin included |
| Open menus and child dialogues | part of the picture, which grows while they are open | not part of it |
| Minimised | keeps drawing | keeps drawing |
| Closed | the stream and the session end | the stream and the session end |
| Cursor | only while it is over the window | only while it is over the window |

The minimised row was measured on Plasma 6.8.2 and GNOME 50.1; Mutter's source reads as if it would stop.

Frames arrive in shared memory or as DMA-BUF.
libwebrtc imports DMA-BUF through EGL and asks for another format when that fails.
Alpha is dropped on the way to the encoder, so rounded corners turn black.
On GNOME an application that draws its own title bar gets a black edge of about 26 pixels, where its shadow is.

## What X11 gives

libwebrtc's X11 window capturer lists normal windows with a title that are not minimised, and needs the Composite extension.
A resized window arrives in its new size.
A minimised one arrives as frames of a single pixel, and a closed one as a permanent error.

## How it is built

- The plugin (our flutter-webrtc fork) sits on the session bus between libwebrtc and the portal.
  It asks for monitors and windows, masked with what the portal has, and takes the restore token and persist mode out, so every share opens the chooser.
  It keeps from the reply whether a monitor or a window was picked.
- The app waits for that answer before it publishes.
  Viewers never get a tile with nothing in it, the picture is measured before the encoder is set up, and the track's name says "window".
  It waits as long as the chooser is open; after 45 seconds the call says that nothing is shared yet, with a way to stop.
  Without a session bus to read the answer from, it publishes at once.
- Under Wayland windows are never enumerated: libwebrtc's window capturer is X11 only and aborts the process, also with Xwayland running.
  The plugin refuses by the same rule libwebrtc picks its capturer by, and the app does not ask.
- On X11 the app's own picker lists screens and windows with a small picture each.
- On X11 the plugin holds back the single pixel frames of a minimised window and reports a pause.
  Viewers keep the last picture and the sharer is told.
- A shared window has no known position, so the screen overlay stays closed (decision 0117) and the sharer is told to look in slim-m for viewers' marks.
- Sound is as it was: a share with sound carries every other application's sound, not only the shared window's.

## What was checked

In virtual machines, with the real app, server and LiveKit, and a second participant that saved the pictures it received: Plasma 6.8.2 and GNOME 50.1 under Wayland, and X11 in Xvfb with openbox.
In each, one window was chosen, made wide, tall and larger, minimised, brought back and closed.
The received picture had the window's own size every time and was never squeezed.
Not checked: DMA-BUF from a real graphics card, scaled displays, and other portals such as wlroots or Hyprland.
