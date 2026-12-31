# 0040 - Mini-player, desktop pop-out and phone picture-in-picture

Status: accepted (parts 1 and 3 built for Android, part 2 built for Linux; iOS PiP is a follow-up)
Date: 2026-09-28

## The ask

The owner, 2026-09-25: the playback-controls fix "still requires the user to unfullscreen and move to another channel to get the video to pause, maybe it's jarring because we currently don't offer a mini player or pop out view for any of the frames / windows".
Decision 2026-09-28: "Pop out window for desktop and phones, mimic discord behavior for this".

Every framed thing in the app is inline in its channel or it fills the window.
Nothing follows you when you leave the channel a call or a stream lives in.

## What Discord does

Three separate mechanisms, one per surface.

1. **In-app mini-player.**
   Leave a call or a stream you are watching and a small floating card keeps playing in a corner of the window.
   It can be dragged, it snaps to a corner, clicking it returns you to the call, and it carries a few controls.
2. **Pop Out (desktop).**
   A stream or a call can be popped into its own always-on-top OS window that survives the main window being minimised.
3. **Picture-in-picture (phones).**
   Backgrounding the app during a video call or a stream hands the video to the OS PiP window on Android and iOS.

The three are independent.
The in-app card needs no OS support, the pop-out needs a second window, and PiP needs native code on each phone OS.

## Decision

Build the three in that order, as three separate pieces of work, and share one rule about what they carry.

**What a mini-player carries is video.**
A remote screen share first, then a remote camera.
An audio-only call already has a surface that follows you: the compact voice strip on phones, and the rail's `RailCallSummary` above it.
A floating card with no picture in it would duplicate both.
Your own share is never previewed back to you.
There is no per-user "watching" state today, so the pick is the first remote publisher in roster order; a real watched-stream choice is a later refinement.

### 1. In-app mini-player (built here)

`CallMiniPlayerHost` wraps the routed pane and floats a card over it while a call is connected, has a feed, and the user is on a different channel than the call.

Amended 2026-12-02 (owner: the floating card "honestly always gets in the way"): at or above `kCompactWidth` the card no longer floats.
`RailMiniPlayer` docks it in the channel rail, above the call bar, at the rail's width and 16:9, where it covers no message or composer; the call bar beside it carries mute and leave, so the card keeps only pop out, stop watching and hide.
Below `kCompactWidth` it floats as described here.
Both read one rule, `miniPlayerShownFeedProvider`, which also hides the card while its feed is in a pop-out window, so the same picture is never drawn twice.

- It renders `VoiceController.screenShareViewFor` and `cameraViewFor`, the same view the call screen and the fullscreen route render.
  Moving between inline, mini and fullscreen is a reparent, never a second subscription or a second LiveKit connection.
- It is draggable and snaps to one of four corners, using the fling velocity so a flick throws it.
  The corner lives in `miniPlayerCornerProvider` and is remembered on the device (amended 2026-11-17: beta testers moved it out of the way of their messages every call).
- Tapping the video returns to the call, the same navigation the voice strip's back button performs.
  The card also has pop out (desktop), stop watching (a share) and hide; mute and leave are on the call strip or call bar beside it.
  Hide keeps the call running and hides the card until the channel changes.
- It hides while the keyboard is up.

**What it never covers.**
The host floats over the routed pane only, not the shell.
On compact widths the pane ends above the voice strip and the keyboard, so the card cannot reach either.
The composer is inside the pane, so the bottom corners rest above a reserve (`miniPlayerComposerReserve`).
Tests drive every corner at phone width and assert the card's rectangle does not overlap the composer's; at desktop width they assert the docked card sits inside the rail.
It also stays off a voice channel's own page: that page offers "Switch to this call" in the middle of the pane, which no corner can clear at every width, so the card hides there and returns on the next other channel.

**Size follows width.**
The floating card is 192 wide; the docked one is as wide as the rail.
Nothing here reads the platform.

**Phones: how it relates to the strip.**
The strip stays.
It is a status surface (rule 6 of `docs/design/desktop-vs-mobile.md`: it pushes content and never overlays it) and it is the only thing that covers an audio-only call.
The mini-player is not a status: it is content the user was watching.
It appears only when there is video, and it floats above the strip rather than replacing it, so a phone in a screen-share call shows both, the card resting inside the pane and the strip below it.
Merging the two would either make the strip grow a video (a banner that overlays) or make the card carry status it has no room for.

**Which rule.**
None of the seven surfaces in the guide describes a persistent, non-modal, draggable card, so this adds rule 8 to the guide: a persistent floating view of content the user chose to watch, allowed only over the routed pane, never over composer, keyboard or a status banner, sized by width.
Rules 6 and 7 are the nearest neighbours and the reason it must not overlay a banner and must not steal focus.

### 2. Desktop pop-out window (built for Linux)

A separate OS window for a stream or share, Discord's Pop Out.

**Options for Flutter 3.47.**
- `desktop_multi_window` 0.3.1 (published 2026-08-26) creates additional windows on Windows, macOS and Linux.
  Each window is its own Flutter engine with its own isolate, so nothing in memory is shared with the main window: not a Riverpod container, not the LiveKit `Room`, not a video texture.
- `window_manager` 0.5.2 is already a dependency and controls one window (size, position, always-on-top).
  It does not create windows.
- I could not confirm a stable first-party multi-window API in Flutter 3.47.0.
  The framework has had multi-window work in progress for desktop, but this record does not depend on it; check the flutter/flutter tracker before starting the card, since a first-party API would replace the plugin.

**What was built, and why it is not the plugin.**
Flutter 3.47.0 ships first-party windowing (`_window.dart`, `_window_linux.dart`): several `FlutterView`s in one engine and one isolate.
A pop-out is a `RegularWindow` hosted through `ViewAnchor`, so it renders the same `screenShareViewFor`/`cameraViewFor` widget from the same `Room`.
There is no second subscription, no second decode and no server token route, which is why `desktop_multi_window` (second engine) was not taken.
- The gate is `isWindowingEnabled`, read from the compile-time define `FLUTTER_ENABLED_FEATURE_FLAGS`, and it is not guarded by `kDebugMode`, so a release build honours it.
- The flutter tool only sets that define on the master channel and rejects it from `--dart-define`, so `client/packages/app/linux/flutter/CMakeLists.txt` appends it to `FLUTTER_TOOL_ENVIRONMENT`.
- `popout_windowing_linux.dart` and `popout_windowing_win32.dart` are the only files that make windows, and with `popout_windowing_native.dart`, which picks one, and `popout_view_focus.dart`, which follows the keyboard, the only ones that import the internal API, so a framework change lands there.
- The API is marked unstable, so a Flutter upgrade can break the build; treat a bump as needing a pop-out check.
- macOS builds do not carry the flag yet, so `popOutSupportedProvider` is false there and no button shows.
- Since 2026-11-22 Windows carries it too (`client/packages/app/windows/flutter/CMakeLists.txt`).
  The Windows engine renders only windows made from Dart: a pop-out beside the runner's own `FlutterViewController` window opened blank on the win11 VM.
  So the runner now runs a bare `FlutterEngine`, as Flutter's `examples/multiple_windows` does, and `claimNativeMainWindow` creates the main window first thing in `main`.
  The runner registers the plugins and its own channels only when Dart reports that window (`windows/runner/main_window.cpp`), because window_manager, tray_manager and media_kit look the window up when they are registered.
  The engine's windowing hears `WM_CLOSE` before window_manager does, so the main window's delegate hands a close to `WindowManagerDesktopWindowPort.onNativeCloseRequested`.
  The Win32 controller has no undecorated option, so the runner takes the title bar away itself (amended 2026-12-02, owner: the frame "is ugly, it should be borderless"): the pop-out's `WM_NCCALCSIZE` makes the whole window client area while `WS_THICKFRAME` keeps snapping and the shadow (`popout_window_proc.cpp`), and the view draws the same drag surface, edges and close as on Linux, which start the OS move or resize through a posted `WM_SYSCOMMAND`.
  It is kept above with `SetWindowPos(HWND_TOPMOST)` (`popout_windowing_win32.dart`).
  On Windows a pop-out opens between frames, never inside one: the engine sizes a new view by waiting on a frame of that size, which cannot come while a frame is being built.
  The engine shows a Dart-made window on its first frame, before window_manager has sized it and taken its title bar, so the runner holds the main window hidden until `lockSplashChrome` asks for it, then shows it with a plain `ShowWindow` on the next drawn frame, as the old runner did on its first frame.
  Cloaking it instead showed black on uncloak and, on the win11 VM, opened behind the focused app.
  The handoff to the saved geometry grows the window in place on Windows, since the engine holds a resize until a frame of the new size is drawn; the handoff's view-size wait subtracts the frameless window's resize borders, measured on the splash, which it used to wait out for its whole five seconds.
  The main window's class brush is the splash colour (sent from the app's theme) and the window clips its children, so an area a resize exposes before Flutter paints it shows that colour, not Windows' white.
  Opening a pop-out can run Dart again while Windows sizes the new view, so `PopOutWindowSet` folds a sync asked for meanwhile into a rerun; the first round opened a second, hidden window that way.
  The flag also turns `showDialog` into OS windows on Windows, so `showInWindowDialog` keeps dialogs in the main window there as on Linux.
- Web never offers it.
- Always-on-top is not requested: the controller exposes no such call, and on KDE the user can set "keep above" from the window menu.
- Since 2026-10-08 the window opens undecorated (`RegularWindowControllerLinux(decorated: false)`): the app draws its own drag area, resize edges and close button, and moving or resizing goes to GTK over FFI (`popout_gtk_drag.dart`). With no OS title bar, "keep above" is no longer one click away on KDE; it is still in the window's Alt+F3 menu.
- Since 2026-12-19 (owner: "only some sides resize the window properly") a side drag on Wayland is free, and the window takes the video's shape again once it holds still (`popout_shape.dart`).
  GTK applies a locked aspect by shrinking the side that is too long, so pulling one side out left the window as it was and only a corner could enlarge it.
- Since 2026-11-05 the pop-out keeps itself above other windows (owner: "make sure they appear always on top"). On X11 that is GTK's keep-above; on Wayland a client cannot ask, so on KDE a short KWin script, loaded over D-Bus, sets `keepAbove` on this process's window titled `slim-m pop-out` (`kwin_keep_above.dart`). Other Wayland desktops have no such hook and leave it as a normal window.
- Keep-above still sits under a focused full screen window, so on KWin the pop-out also gets a window rule in the user's `kwinrulesrc` that puts the window titled `slim-m pop-out` in the popup layer (`kwin_window_rule.dart`).
  It is written only where KWin is running, once per pop-out (a rule already in place is left alone and KWin is told to reload only when something changed), and a failed write is reported rather than ignored.
  Closing the pop-out removes the group and its entry in the rule list again, so nothing stays in the user's config; a crash can leave the rule behind, and the next pop-out reuses it.
- Since 2026-12-29 (a user asked for it) a pop-out can go full screen: a button beside close, F, or a double click, and Escape to leave.
  It is the platform's own full screen (`RegularWindowController.setFullscreen`), so the window manager picks the screen the window is on and puts the window back afterwards.
  - The view draws no drag surface and no resize edges then, and its controls and the pointer go after a rest as in the main window's full screen view.
  - A press on the picture is no drag yet; the first few pixels of movement are. A drag gives the pointer to the window manager, so one begun on the press swallowed the double click.
  - On Linux the state is whatever the window manager reports, so its own shortcut works too.
    The video's shape has to let go of the window before full screen is asked for: GTK otherwise cuts the size the compositor hands out down to that shape.
    Full screen that a Wayland compositor starts itself comes too late for that, so the window leaves it and asks again once, half a second later.
  - Keep-above is off for the time it lasts, or nothing could be brought in front of it.
    KWin's rule goes by the window's title and is shared by every pop-out, so a full screen one takes another title (`popOutFullScreenTitle`) and leaves the rule in place for the others.
    KWin numbers windows that share a title ("slim-m pop-out <2>"), and the keep-above script means those too.
  - A picture that changed shape meanwhile gets a window of its new shape on the way back, at the width the window had.
  - On Windows see "Full screen on Windows" in `docs/window-states.md`.
- `decorated: false` alone is not enough on KWin under Wayland: GTK3 then asks for server-side decorations and KWin draws its own title bar. The window also announces client-side decorations (`gdk_wayland_window_announce_csd`) before it first maps, since GTK only sends the mode at map time.
- Checked on the owner's KDE Wayland box with a release build, a real LiveKit SFU and a remote camera: the window renders live video and keeps updating while the main window is minimised.

**Sharing the LiveKit track (the second-engine option, not taken).**
It is not feasible to hand the existing track to a second engine: a texture belongs to the engine that created it.
The honest options are:
- The pop-out opens its own subscribe-only LiveKit connection for the one publisher and renders that.
  This is a second subscription, which contradicts the mini-player's "no second subscription" rule, and costs a second copy of the stream's bandwidth on the SFU and the client.
  It needs a token from the server that admits a hidden, non-publishing participant, which is a server change.
- Or the main engine keeps decoding and streams frames across a platform channel.
  This is a copy per frame and is not worth it at share resolutions.
- The first is the recommendation if the owner accepts the cost.
  Nothing in the app should call it a mini-player then, because it is a different pipeline.

**Wayland and KDE (the owner's box).**
Always-on-top is a request under Wayland, not a right: compositors may ignore it, and a client cannot position its own window.
KDE Plasma honours "keep above" set by the user through the window menu and by rules, but a Flutter window asking for it is not guaranteed.
This needs a test on the real box before the card is scoped further.
X11 and Windows and macOS are not affected in the same way.

**Web.**
A browser popup (`window.open` with a size) can hold a second page, but it cannot share the tab's LiveKit room either, so it would be the same second-connection design.
Recommendation: no pop-out on web at first, and say so in the UI by not offering the button.
The browser's own picture-in-picture for a `<video>` is a separate, cheap option that needs the track attached to a video element.

### 3. Phone picture-in-picture (Android built, iOS follow-up)

**What shipped for Android.**
No plugin: `PictureInPictureBridge.kt` is about 60 lines, and `floating` and `simple_pip_mode` would each add a dependency for the same two platform calls.
Dart reports eligibility (a connected call with a remote share or camera, the mini-player's own pick) over `top.npcserver.slimm/picture_in_picture`.
Android 12 and later enter through auto-enter, earlier versions through `onUserLeaveHint`.
While the OS shows the window, `PictureInPictureGate` hides the routed app (still mounted, so state survives) and fills the view with the feed.
A hold on video interest keeps the track subscribed, because the voice canvas would otherwise cull a tile it believes is off screen.
Not built: the OS window's own remote actions (mute, hang up), which need a `RemoteAction` and a broadcast receiver.

OS PiP for video when the app is backgrounded during a call or stream.

**Android.**
`floating` 6.0.0 and `simple_pip_mode` 1.1.0 wrap `enterPictureInPictureMode`, and both are Android only.
The activity needs `android:supportsPictureInPicture="true"` and `resizeableActivity`, and the app must decide when to enter (on user-leave-hint, when a call with video is active).
The PiP window shows the whole Flutter view, resized, so the app needs a PiP-shaped layout, which is where the mini-player's card is a good candidate to render.
It has no path to a second engine, so this one does share the track for free.

**iOS.**
There is no maintained Flutter plugin for a live remote video track.
`AVPictureInPictureController` needs an `AVSampleBufferDisplayLayer` fed with the frames (iOS 15+ `AVPictureInPictureController.ContentSource` with a sample buffer layer for live video) and an active `AVAudioSession` in the playback or play-and-record category.
That means native Swift that taps the WebRTC renderer for the track, which livekit_client does not expose today.
The Runner's `Info.plist` already lists `voip` and `remote-notification` under `UIBackgroundModes`.
PiP itself needs the `audio` background mode for a stream with no call, and hygiene's iOS wiring checks read that plist, so adding the mode is a change to a gated file that has to keep them green.
It also cannot be validated on Linux or in CI; it needs a real device via TestFlight, and the iOS release path is on hold until the sprints finish.

**Compact width and the strip.**
Once the app is backgrounded there is no in-app layout to reconcile, so the strip and PiP never show together.

## Sequence

1. In-app mini-player (this PR).
   Pure Flutter, every platform, no new dependency.
2. Android PiP.
   Smallest native surface, shares the track, and gives the owner's phone the behaviour first.
3. Desktop pop-out, gated on two owner answers: a Wayland always-on-top test on the KDE box, and whether a second subscribe-only connection is acceptable.
4. iOS PiP, last: native sample-buffer work, a gated plist change, device-only validation.

Follow-up cards: desktop pop-out window, and phone picture-in-picture (Android first, iOS after).

## Not decided here

- A real "watched stream" selection, so the mini-player carries the share the user picked rather than the first one.
- Carrying module scenes and the watch-party video, which the source card names.
  Both render through the call view today, so they arrive with the same feed once they publish a track; if a module scene is not a track it needs its own reparent story and a separate card.
