<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# macOS backlog

See [README.md](README.md) for what "confirmed" and "suspected" mean here and how this differs from `docs/BACKLOG.md` and `docs/OPEN-QUESTIONS.md`.

~~The same reframing as Windows applies here: **there is no macOS client target in this repository.**~~
Scaffolded 2026-08-12: `client/packages/app/macos/` exists now (`flutter create --platforms=macos .`, adjusted to project convention), and `client-macos-ci.yml` compiles it, unsigned, on every push and PR that could plausibly touch it.
Everything below the two struck entries just under this paragraph is still unverified rather than broken - a compile is not a run, and nothing here has reached a real Mac's screen - and should still be read that way.

## Confirmed

~~**No `macos/` platform directory exists under `client/packages/app`.**~~
Fixed 2026-08-12: `flutter create --platforms=macos .` was run from `client/packages/app`, producing the standard `macos/Runner.xcodeproj` tree next to the existing `android`, `ios`, `linux` and `web` directories.
Two adjustments to the generated defaults, matching the naming this repo already uses everywhere else: `PRODUCT_BUNDLE_IDENTIFIER` set to `top.npcserver.slimm` (the flag-driven default came out `top.npcserver.slimmApp`, which matches no other platform's bundle id), and `CFBundleDisplayName` added as `slim-m`, matching `ios/Runner/Info.plist`'s own `CFBundleDisplayName`.
`PRODUCT_NAME` (the internal build product's filename, `slimm_app.app`) was deliberately left at the generator's own value rather than renamed to match iOS's shorter `CFBundleName` - `RunnerTests`' `TEST_HOST` and the Xcode scheme both hardcode that filename in several places the generator does not derive from `AppInfo.xcconfig`, and `CFBundleDisplayName` is what a user actually sees, so there was nothing real to gain by chasing full parity there for the risk of a stale reference `flutter build macos` alone would not have caught.
The scaffold resolves plugins through Swift Package Manager, not CocoaPods - there is no `macos/Podfile`, matching how this project's `ios/` already has none - since every native plugin this client depends on (`window_manager`, `tray_manager`, `screen_retriever`, `flutter_webrtc`, `firebase_core`, `firebase_messaging`, `flutter_secure_storage_darwin`, `audioplayers_darwin`) ships a `Package.swift` for macOS alongside its podspec, confirmed by reading each one's cached package directly rather than assumed.
`MACOSX_DEPLOYMENT_TARGET` was the generator's own default, 10.15, the minimum `firebase_core`, `firebase_messaging` and `flutter_webrtc` declare for macOS.
It is 12.0 since 2026-11-18, because Xcode 27 refuses anything lower; Flutter 3.47's migration had already been making that edit to the working copy at every `flutter build macos`, so the shipped builds were 12.0 before the committed project said so.

**Entitlements were added deliberately, not left at the generator's bare `app-sandbox` default, and each is one plugin's requirement rather than a guess.**
`Runner/DebugProfile.entitlements` and `Runner/Release.entitlements` both gained `com.apple.security.network.client` (outbound HTTP/WebSocket to a self-hosted server - under App Sandbox this is not implied by the generator's own pre-existing `network.server`, which is only the inbound Dart VM service port a debug/profile run's tooling attaches to, and every `socket()` call fails closed with `EPERM` without it), `com.apple.security.device.audio-input` and `com.apple.security.device.camera` (`livekit_client`/`flutter_webrtc` open a mic for a voice call and a camera for video), and `com.apple.security.files.user-selected.read-only` (`file_picker`'s `NSOpenPanel`-driven attachment upload needs read access to whatever the user picks, which a sandboxed app does not get for free).
`Runner/Info.plist` gained `NSCameraUsageDescription`/`NSMicrophoneUsageDescription`, copied from `ios/Runner/Info.plist`'s own two keys and its own reasoning (a linked SDK referencing either API with no purpose string is a store-review rejection, whether or not the feature is ever reached) - the two keys exist on iOS for App Store review specifically, and are kept here on the same belt-and-braces logic even though nothing about a macOS distribution channel has been decided yet.
None of this has been confirmed to actually work: a sandboxed macOS app whose `network.client`/`device.audio-input`/`device.camera` entitlements are missing or malformed fails at *runtime*, not at compile time, so the CI job below cannot see a wrong entitlement - only a real launch, on a real Mac, with a real self-hosted server, would.

~~**No CI workflow builds, tests, or type-checks a macOS desktop target.**~~
Fixed 2026-08-12: `.github/workflows/client-macos-ci.yml` runs `flutter build macos --debug`, on `macos-latest` then and on `xcode-27` since 2026-11-18.
It first ran on every push to main touching `client/**` and every PR touching the macOS-relevant subset (`client/packages/app/macos/**`, `rtc`, `platform`, the workspace and app lockfiles), the same path-scoping shape `client-ios-ci.yml` uses for its own release-configuration build.
Since 2026-09-29 it runs nightly and on `workflow_dispatch` only: it gates nothing, so it no longer takes a macOS runner per merge.
Deliberately **not** a required check: when it landed it had never run against a real GitHub runner (this environment has no macOS host to try it against first), and `docs/ci.md`'s own account of `client-ios-ci.yml`'s early history is a direct warning against trusting an unexercised macOS/Xcode job on the first try.
Deliberately compile-only and unsigned: no `DEVELOPMENT_TEAM`, no provisioning profile, no `GoogleService-Info.plist` is injected, matching `client-ios-ci.yml`'s own simulator build, which carries none of the iOS store-signing secrets either - a Debug build's default `CODE_SIGN_STYLE = Automatic` ad-hoc-signs itself ("Sign to Run Locally") with no Apple account of any kind, which is what actually makes an unsigned compile check possible at all.
There is still little automated signal past "does it compile": the one test on this target is the self-update install test, `client/packages/app/test/desktop/self_update/macos_install_test.dart` (nothing here has an XCTest-worthy macOS-specific invariant the way iOS's CallKit report does), and no store, notarization, or distribution path exists - see below.

~~**No macOS packaging exists, and none is documented as planned.**~~
Superseded: `desktop-clients.yml` builds an ad-hoc signed macOS zip that is attached to the client release and is the artifact the per-user self-update reads (decision 0041).
What follows is the finding as first written, kept as history: `packaging/` still holds `fedora/`, `linux/` and `rpm/` only, and `client-macos-ci.yml` builds an unsigned `.app` bundle that is never zipped, dmg'd, notarized, or attached to a release.
`docs/ROADMAP.md`'s Phase 9 packaging deliverable names Linux (Flatpak, rpm) and the iOS TestFlight path; it does not name a `.dmg`, a notarization step, a Homebrew cask, or the Mac App Store anywhere.
See "Notarization, code signing, and Gatekeeper are entirely unaddressed" below for what a real, distributable build still needs before this line can move to Confirmed.

**Per-participant call volume (`Helper.setVolume`) is one of the three platforms confirmed to actually work, unlike its Linux and Windows siblings.**
Confirmed from the pre-trim the pre-trim `CLAUDE.md`'s "Moderating a member" section: "Android, iOS, macOS work. Their native track lookups fall back to scanning the peer connection's transceivers, so a remote track is found."
`client/packages/rtc/lib/src/audio_gain.dart`'s `supportsParticipantVolume` already includes `lk.PlatformType.macOS` in its allow-list (confirmed by reading the file), so now that a macOS target exists this control is enabled by the platform gate with no further client-side change needed - still unconfirmed on a real device, since the compile-only CI job proves it builds, not that a call's volume slider actually moves anything.
This is the strongest positive signal anywhere in this file: it is read from source and matches the code that already ships and is tested on the two platforms (iOS, Android) that do have a real target.

**macOS has the most promising path to camera background blur of any desktop platform, and it still needs new native code that does not exist yet.**
Confirmed from `docs/research/background-blur-spike.md`: macOS shares the same `VideoProcessingAdapter`/`ExternalVideoProcessingDelegate` native hook as iOS (`common/darwin/Classes/`, mirrored into `macos/Classes/` inside `flutter_webrtc`), and Apple's Vision framework (`VNGeneratePersonSegmentationRequest`, iOS 15+/macOS 12+) is a first-party, no-dependency, Neural-Engine-accelerated segmentation model available on macOS with no bundled model or extra licence.
The spike is explicit that this hook has **no Dart binding today**: "grepping every native `.m` file for callers of `addProcessing:` finds only the plugin's own internal use... never a `MethodChannel` handler that would let Dart register one."
Building it would be "genuinely buildable today with no new third-party dependency," in the spike's own words, and is described as the same shape of work as the existing `BroadcastBridge` Swift bridge already shipped for iOS screen share (the pre-trim `CLAUDE.md`, "The one-flag iOS screen share fix").
*Action, if camera blur is ever prioritized*: macOS (bundled with the iOS-first work, since both use the same darwin native hook and the same Vision-framework model) is the platform most likely to be worth doing first, per the spike's own recommendation, once camera publishing itself ships.

**The engine refuses semantics updates that the framework sends, and a screen reader's next question could end the app. Worked around in Dart.**
Found 2027-01-01 from two crash reports of the lab's Mac: a null read at 0x48 in `FlutterPlatformNodeDelegate::ChildAtIndex` (`flutter_platform_node_delegate.cc:90`), called by `-[AXPlatformNodeCocoa AXChildrenInternal]`, in Flutter 3.47.0.
The framework lists a node under a new parent without sending the node, or sends one that nobody lists, mostly for what an `OverlayPortal` (a slider's value, a tooltip, a menu) draws while a page fades in.
`AXTree::Unserialize` then gives up halfway: the children are changed and the cached count of them is not, so the next question reads past the last child.
From the first refusal on, the engine also sends no accessibility events, and parts of the tree stay old or missing.
Windows has the same engine code and gets the same repair; Linux, the phones and the web have code of their own.
`lib/src/desktop/semantics_update_repair.dart` keeps the last data per node and makes each update one the engine accepts: it adds what is missing, keeps back what nobody lists, and splits a nested move in two.
It hides nothing that the framework lists, except a node that was never sent, for one frame.
A node that gets a new parent without being sent is asked for again too, since its place is given within its parent.
Upstream: flutter/flutter issues 182444, 193588, 196872 and 198684.
*Remove it when* the Flutter in use has the engine changes #197435 and #195448 and no longer leaves the tree half changed after a refusal, and the stock half of `test/desktop/semantics_update_repair_test.dart` reports no refusals.
No stable release had them on 2027-01-01 (3.50.4 has one of the framework's fixes, #193372).

**The engine cut the entries of a message menu down to a sliver. Worked around in the same repair.**
Measured 2027-01-01 on the lab's Mac: 8 of 8 entries reached the accessibility tree almost without height and in the wrong place, though drawn right.
The bridge marks every node with children as clipping them (`accessibility_bridge.cc:443`) and counts each node's place from its parent (`accessibility_bridge.cc:206`), so `AXTree::RelativeToTreeBoundsInternal` (`ax_tree.cc:813`) cuts a node off at every box above it.
An `OverlayPortal`'s content (menu, submenu, toolbar, tooltip, popover) hangs under its anchor in that tree, so it was cut off at the message row.
`lib/src/desktop/semantics_overlay_room.dart` widens the boxes above such content until they hold it, and takes the room back when it closes; no node moves, so the reading order is the framework's.
While an overlay shows, a screen reader's frame around the anchor (and around the panes that do not already hold the overlay) is larger than what is drawn there.
Pointing beside an open menu, inside the widened box, answers the anchor's row rather than what is drawn there.
A text field that anchors an overlay (the canvas note field's suggestions) is widened itself, and a Mac's native text field takes its frame from that node; left so, as the suggestions hang under it and would be cut off.
Room is made only for nodes with words or actions.
The silent window-sized nodes an overlay comes in are told no larger than that, and an overlay that stays attached and empty (a hover toolbar after its first hover) gets a 1 px box off the window, as Windows answers a pointer with a nameless node too.
With no overlay attached nothing extra is sent, and an empty one is told anew only when it changes, though an attached one is still looked through on every update; with a menu open it measured about 10 µs an update at 400 nodes and 45 µs at 2400.
Not yet confirmed on a Mac or on Windows: only against a model of the engine's rule (`test/support/engine_semantics_tree.dart`).
*Remove it when* the engine no longer clips every parent's children (the TODO above `kClipsChildren`); the stock half of `test/desktop/semantics_overlay_room_test.dart` then fails.

## Suspected

**No measured performance number exists anywhere for the Vision-framework segmentation path, on macOS or iOS.**
`docs/research/background-blur-spike.md` is explicit about this gap in its own "what this spike did not settle" section: "A measured inference number for Apple's Vision framework on a real iPhone. Only a vendor 'milliseconds' claim and one anecdotal report of lag in an unrelated integration" (a developer forum thread describing a lagging feed from `VNGeneratePersonSegmentationRequest` "in a macOS camera-extension integration," found by search and explicitly not independently verified by the spike itself).
The frame-budget analysis in that document is measured only for Android (a Pixel 9, via a primary-sourced GitHub issue), not for any Apple platform.
This does not contradict the confirmed entry above that macOS/iOS have the best available *seam*; it means "the seam exists and is fast per Apple's own claim" is one step short of "measured fast enough on this project's own target hardware."

**Screen-share audio (2026-08-13) has no path on macOS through this app's capture seam, confirmed by reading the code that runs there rather than assumed.**
`common/darwin/Classes/FlutterRTCDesktopCapturer.m`'s `getDisplayMedia` - the file macOS shares with iOS's own desktop-capture path, distinct from the Windows/Linux `common/cpp` implementation - hardcodes `'audio': false` in the stream info it returns and always answers an empty `audioTracks` list; nothing in that file inspects the `audio` constraint at all.
`client/packages/rtc/lib/src/screen_share_audio.dart`'s `supportsScreenShareAudio` correctly excludes macOS (confirmed by reading the file: only web and Linux), so once a macOS target exists the toggle this feature added stays absent there rather than present-and-silently-inert, the same "absent, never disabled" rule `supportsParticipantVolume` already established for call volume on this platform.

**Screen share is entirely unverified on macOS, in either direction.**
The confirmed, tested screen-share findings in this project (the Fedora Wayland segfault-on-window-enumeration bug and its fix, the iOS `BroadcastManager` double-capture collision and its fix) are both platform-specific and neither transfers to macOS by inference.
`client/packages/rtc/lib/src/desktop_sources.dart`'s doc comment notes, read from source rather than observed running, that "macOS and Windows have no such native picker of their own, so this app's sheet stays their only one" - the same point made in the Windows file, meaning the app's own source-picker sheet is expected to be macOS's only chooser, unlike Linux's Wayland portal.
Whether `flutter_webrtc`'s macOS desktop capturer actually enumerates and captures screens correctly has never been checked here.
*What would confirm or refute this*: now that macOS is scaffolded, run the same enumerate-then-capture probe CLAUDE.md describes for Fedora - on a real Mac, which this environment still does not have; `client-macos-ci.yml` compiling the capturer proves nothing about whether it finds a screen.

**Notarization, code signing, and Gatekeeper are entirely unaddressed - and, unlike the rest of this file, a real target now exists for that to block on.**
Superseded 2026-12-30: `scripts/sign-macos-app.sh` signs the release zip with a Developer ID certificate and has Apple notarize it, see `docs/ci.md`; what follows is kept as history.
`client-macos-ci.yml` deliberately builds `flutter build macos --debug` with no `DEVELOPMENT_TEAM` set, which ad-hoc-signs itself ("Sign to Run Locally") and needs no Apple account - fine for a compile check, useless for anything a person outside this box would run, since Gatekeeper refuses an ad-hoc-signed app on a machine that did not build it.
What is genuinely still missing, itemised against the closest existing precedent (this project's own working iOS signing pipeline, documented in the pre-trim the pre-trim `CLAUDE.md`'s "Driving the Apple Developer portal" and "Push credentials and identifiers" sections):
a macOS-capable code-signing certificate under the same `76S78SUWVM` Apple team (either "Developer ID Application" for a direct-download `.dmg`, or a Mac App Store distribution certificate, which are mutually exclusive per the distribution channel actually chosen - that choice is not made anywhere in this repository);
a notarization credential (`xcrun notarytool`'s app-specific password or an App Store Connect API key, the same kind of credential `~/.secrets/slim-m/asc-api-key-A94NDY63N8.p8` already is for iOS) stored the same way every other secret in `~/.secrets/slim-m/` is, plus its GitHub Actions secret counterpart;
a release job - a macOS sibling to `release.yml`'s `ios-testflight` - that actually runs `codesign`, `xcrun notarytool submit --wait`, and `xcrun stapler staple` against a Release (not Debug) build, and either a `.dmg` or Mac App Store upload step depending on the distribution decision above;
and, if App Sandbox stays on for the release build the way it is for this compile-only one, `com.apple.security.network.client` and friends re-verified against the *signed* binary, since a sandbox violation a Debug ad-hoc build never surfaces can still be the reason a notarized build gets flagged.
None of this needs deciding to scaffold or compile the target, which is why it was not blocked on here; it does need deciding, and it needs the owner's Apple Developer account, before this app can reach anyone who is not this repository's own CI runner.

**A frameless, custom title bar would need macOS-specific chrome (traffic-light window controls, top-left, with specific insets), and nothing has been built ~~or spiked~~ for it.**
Half corrected 2026-08-11: it has now been spiked, in [decision 0012](../decisions/0012-desktop-window-shell.md), built for Linux in PR #533.
That record settles the macOS shape on the owner's own instruction ("I don't mind aligning by just having an if macos: give them mac styled bar") - frameless, drawing its own bar content, keeping the native traffic lights top-left rather than drawing close/minimise glyphs, with the red button hiding the window while the app stays in the Dock.
~~Nothing macOS-specific was built, and the record says so about itself: every macOS statement in it is design intent, not a tested fact, since this client still has no `macos/` directory.~~
Half corrected again 2026-08-12: the `macos/` directory this line cited as the reason nothing could be built now exists, and the Dart side was already carrying the macOS branch this record designed - `close_behavior.dart`'s `DesktopPlatform.macOS` case, `title_bar.dart`'s `isMac` check, and `tray_availability.dart` treating any non-Linux platform as always available all predate this scaffolding job and needed no change to compile against a real macOS target.
What genuinely remains unbuilt is the native half: `DesktopWindowShell._bringUpWindowAndTray` only calls `hideTitleBar()` for `DesktopPlatform.linux` today, so a macOS build still gets the OS's own titled window rather than the frameless-with-native-traffic-lights bar decision 0012 designs, and the Dock-menu bridge (`NSApplication.applicationDockMenu`) that record names as "not needed now" is still exactly that.
`docs/BACKLOG.md`'s "A frameless window with our own title bar" entry names this directly, deferred rather than declined: "macOS traffic lights top-left with specific insets, Windows controls top-right, Linux depending on the desktop environment. A single custom bar that ignores that feels foreign on at least two of them."
See the same entry noted in [windows_backlog.md](windows_backlog.md) and [linux_backlog.md](linux_backlog.md).

**`flutter_secure_storage`'s macOS backend (Keychain) has never been exercised at runtime, though it is the most standard of the desktop backends.**
`client/packages/platform/pubspec.yaml` depends on `flutter_secure_storage: ^10.3.1` (the same key-storage seam noted in the Windows file), and its `flutter_secure_storage_darwin` plugin (confirmed present in `client/pubspec.lock`, shared between iOS and macOS) backs both platforms' Keychain access with the same code, and ships a macOS `Package.swift` alongside its podspec (confirmed by reading the cached package directly), so `client-macos-ci.yml` should link it - not yet confirmed, since this job has never actually run against a real GitHub runner.
Because this plugin already ships and is presumably exercised indirectly via the iOS build, it is the single lowest-risk unverified item in this file; it is listed as suspected only because no macOS-specific *run* has ever actually exercised a real Keychain read or write, which a compile-only job cannot do even once it goes green.
