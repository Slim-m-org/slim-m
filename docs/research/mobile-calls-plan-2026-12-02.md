# Mobile calls: phone-call style vs app-audio style

Date: 2026-12-02.
Status: research and recommendation only, nothing edited.
Everything below is read from source; nothing was run on a device.

## 1. What a slim-m call does on a phone today

### iOS

Every call joined from the app is reported to CallKit, DM or space voice channel alike.
`client/packages/app/lib/src/features/voice/providers/voice_call_lifecycle_report.dart` calls `lifecycle.callStarted(callId: channelId, displayName: 'Voice call', direct: direct)` on `connecting`.
`client/packages/app/lib/src/features/voice/providers/voice_session_sync.dart` (line ~93) computes `direct` from `isDirectCall`.
`client/packages/platform/lib/src/call_lifecycle_channel.dart` sends it over the `top.npcserver.slimm/call_lifecycle` channel.
iOS ignores `direct`: a grep of `Runner/*.swift` for it finds nothing, so `OutgoingCallLifecycle.callStarted` in `client/packages/app/ios/Runner/VoiceCallReporter.swift` always requests a `CXStartCallAction` (handle type `.generic`, value "Voice call").
Only Android filters on `direct` (`ActiveCall.reportsToTelecom` in `client/packages/platform/android/src/main/kotlin/top/npcserver/slimm/platform/ActiveCall.kt`).

CXProvider configuration (`client/packages/app/ios/Runner/VoipCallHandler.swift`, around line 388):
- `localizedName` "slim-m", `supportsVideo = false`, `maximumCallsPerCallGroup = 1`, `.generic` handles.
- `includesCallsInRecents = false`, so slim-m calls do not appear in the Phone app's Recents.
- `ringtoneSound = callkit_ringtone.wav`.
- Hold, grouping and DTMF are turned off per call (`unsupportedFeatures()`).

Why it was built this way: issue 212 and `docs/research/appstore.md`.
A call held by CallKit gets background execution, a Dynamic Island or green status pill, and a lock-screen call screen.
`docs/research/appstore.md` rejected `UIBackgroundModes: audio` as a keep-alive shortcut (guideline 2.5.4), then `docs/decisions/0057-ios-background-modes.md` reversed that and declares `audio`, `remote-notification` and `voip`.
So `audio` is already declared and honest for a live mic and playout session.
It is the real reason a space voice channel does not strictly need CallKit to keep running in the background.

Audio session:
- `CallAudioHandOff` and `WebRTCAudioGate` in `VoipCallHandler.swift` set WebRTC's `useManualAudio`, hold `isAudioEnabled` off until CallKit's `provider(_:didActivate:)`, and fall back to enabling it after 5 seconds.
- No app code sets the category.
  livekit_client 2.13.1 `audio/audio_session_policy.dart` automatic mode applies `playAndRecord`, options `allowBluetooth`, `allowBluetoothA2DP`, `allowAirPlay`, mode `voiceChat` (or `videoChat` when speaker output is preferred).
  There is no `mixWithOthers` and no `duckOthers`.
- A grep for `AppleAudioConfiguration`, `AndroidAudioConfiguration`, `setAudioSessionOptions` and `manualAudio` in `client/packages/{rtc,app}/lib` finds nothing, so these are the library defaults.
- `client/packages/rtc/lib/src/speaker_route.dart` toggles speaker versus earpiece via `AudioManager.setSpeakerOutputPreferred`, offered only where there is no output picker.
- Mute is mirrored both ways with the system call UI (`CallMuteBridge`).
- Hang up from the system UI ends the room (`onHangUp`).
- Hold music (`HoldMusicChannel.swift`) and clip playback (`SoundClipChannel.swift`) refuse to run unless the category is already `playAndRecord`.

Incoming DM ring on iOS (`docs/decisions/0057`):
- Server seals the envelope to the device VoIP token (`push/call_ring.rs`), the relay sends a `voip` push to `<bundle>.voip`.
- `VoipCallHandler.handle` always reports to CallKit before completing, because an unreported VoIP push gets the app killed and the privilege revoked.
- The caller shows as the generic "Incoming call" because the Swift side has no key to open the seal.
- A 30 second ring timer ends it as unanswered.
- Gates: `VoipCallHandlerTests`, `scripts/lib/test_ios_voip_invariant.py`.

### Android

- DM calls only go to Telecom while connected: `SlimmOngoingConnection` is self-managed (`PROPERTY_SELF_MANAGED`, `setAudioModeIsVoip(true)`), placed through `TelecomManager.placeCall` with the `MANAGE_OWN_CALLS` permission.
  Its own comment says a space voice channel in the system call list "would take over audio routing and hold or drop a cellular call".
- Incoming ring: FCM data push goes to `IncomingCallNotifier.kt`, which posts a `CallStyle` full-screen notification (`IncomingCallActivity`) and calls `addNewIncomingCall` for a `SlimmConnection`, best effort.
- Foreground service: `CallForegroundService.kt`, `foregroundServiceType="microphone|camera|mediaProjection"` in `client/packages/platform/android/src/main/AndroidManifest.xml`, narrowed at runtime to the permissions held (Android 14 throws otherwise), notification category `CATEGORY_CALL`, importance low.
  It runs for every connected call, DM or channel.
- Audio: livekit `AndroidAudioSessionConfiguration.communication` default: `AudioManager.MODE_IN_COMMUNICATION`, stream `voiceCall`, usage `voiceCommunication`, content `speech`, audio focus `gain` (`audio/audio_session.dart` lines ~280-290).
  Focus `gain` makes other apps stop (music pauses) instead of duck.
- Android has no CallKit-style Recents entry for self-managed calls.
- All of Android's call integration is unconfirmed on hardware (`docs/os_backlog/android_backlog.md`, the paragraph on the full-screen intent and Telecom).

## 2. What Discord does (from public behaviour, not from slim-m docs)

I did not verify these against Discord's binaries, so treat them as well known behaviour to confirm side by side on a phone.

Voice channels, both platforms:
- Not CallKit or Telecom calls.
- No Recents entry, no phone-call lock screen, no green call pill.
- iOS shows the system orange or red mic indicator, a status bar tint and a lock screen "now playing"-style or app notification.
  It relies on `UIBackgroundModes: audio` and an active `playAndRecord` session.
- Android runs a foreground service with a persistent notification (Mute, Deafen, Disconnect actions).
- Audio session is call-like (`voiceChat` and `MODE_IN_COMMUNICATION` style), so music from other apps is interrupted or ducked while you are connected.
  Users commonly report that Spotify pauses when joining, so this is not fully "music keeps playing" either.
- Bluetooth: HFP headset audio, with AirPods mic controls working.

DM or group calls:
- iOS: incoming ring is a PushKit VoIP push and a CallKit incoming call (full-screen answer UI on lock screen).
  Once answered it behaves as a CallKit call.
- Android: a high priority push and a full-screen intent notification, with Telecom integration.

What each model buys or costs:

| Concern | CallKit / Telecom call | Plain background audio (foreground service or `audio` mode) |
| --- | --- | --- |
| Ringing a killed app (iOS) | Required: only PushKit and CallKit may wake a killed app to ring | Not possible, only a normal push notification |
| Background survival | Strong, system treats it as a call | Good while audio is live; iOS can still kill on memory pressure, Android needs foreground service |
| Lock screen UI | Full phone-call UI | App notification and media-style controls |
| Recents | Optional, off here already | Never |
| Real phone call arrives | System holds or ends one side, strict | App gets an interruption, we handle it |
| Music from other apps | Stopped (call session) | Can duck or mix if the session options allow |
| Bluetooth buttons | Answer, end, mute from headset | Play or pause and media buttons only; mic via HFP still works |
| CarPlay, Siri, AirPods mute | Works | Does not |
| Privilege risk | App can be killed or VoIP privilege revoked if a push is unreported (iOS) | None |
| Play policy | Self-managed Telecom is fine | Foreground service type must match real use |

## 3. What makes slim-m feel "like an actual phone call"

Ordered by how likely each is the user's complaint.

1. Every iOS channel join is a CallKit call.
   - A green pill or Dynamic Island call entry, a lock-screen call UI, and the system "slim-m" call banner appear for a space voice channel, not only for a DM ring.
   - Files: `VoiceCallReporter.swift` (`callStarted`, ignores `direct`), `voice_call_lifecycle_report.dart`, `call_lifecycle_channel.dart`.
   - The placeholder name "Voice call" is shown to the system UI as the other party.
2. CallKit owns the audio session for the whole call.
   - `CallAudioHandOff` in `VoipCallHandler.swift` holds WebRTC audio until CallKit activates the session.
   - Other apps' audio is interrupted, and a real phone call, FaceTime or another VoIP app pre-empts slim-m exactly like a phone call.
3. Audio session category and mode are phone-call style.
   - `playAndRecord` plus `voiceChat` with no `mixWithOthers` or `duckOthers`, from livekit defaults (`audio_session_policy.dart`).
   - `voiceChat` applies the voice processing unit: media volume drops, the output goes through the receiver or call volume curve, and Bluetooth switches to the low quality HFP profile (`allowBluetooth`), which is the most "phone call" sounding thing on AirPods.
4. Earpiece routing on iOS.
   - `voiceChat` defaults to the receiver until the speaker is chosen, as in a phone call (`speaker_route.dart` lets the user pick).
5. Android DM calls are Telecom calls.
   - `SlimmOngoingConnection` makes it a system call: audio mode `MODE_IN_COMMUNICATION`, other VoIP and cellular interplay, Bluetooth routed as a call.
   - Files: `ActiveCall.kt`, `SlimmOngoingConnection.kt`.
6. Android audio focus `gain` and `voiceCall` stream.
   - Pauses music (not ducks) and uses call volume.
   - Source: livekit defaults `AndroidAudioSessionConfiguration.communication`.
7. Not the cause: Recents.
   - `includesCallsInRecents = false`, so a slim-m call does not appear in the Phone app Recents already.
   - If the user means the call-style entry in the call list, check whether it shows in the CallKit UI history; I cannot confirm that from source.

## 4. Recommended Discord-like model

### Principle

CallKit and Telecom only for ringing and answering DM calls.
Space voice channels are plain background audio: `UIBackgroundModes: audio` on iOS, a foreground service on Android, no CallKit, no Telecom, a media-like session that can coexist with other audio.
This matches the existing Android rule in `ActiveCall.reportsToTelecom` and is mostly an iOS change.

### Decisions to confirm with the owner first

1. Does a DM call, once answered, stay a CallKit call (Discord does) or drop to a plain session after answering?
   Recommendation: keep CallKit for DM calls for their whole life.
   It buys CarPlay, AirPods mute and the lock screen call UI, and a real incoming call is handled by the system.
2. Should voice channels try to let music keep playing?
   - Mixing with a live mic means `playAndRecord` with `mixWithOthers` and mode `default` or `videoChat`, losing the voice processing unit, so echo cancellation must come from WebRTC's software AEC.
   - On a phone speaker this risks echo.
   - Recommendation: offer it as a setting, "Let other audio keep playing", default off on speaker and default on when headphones are in (see work items).
   - The cleaner compromise is `duckOthers`, which lowers music instead of stopping it.

### Work items

| # | Item | Files | Effort |
| --- | --- | --- | --- |
| 1 | iOS: only report DM calls to CallKit. Honour `direct` in `callStarted`: when false, do not request `CXStartCallAction`, do not engage `CallAudioHandOff` (leave WebRTC managing the session), and make `callConnected`/`callEnded`/`callMuted` no-ops for that call id | `client/packages/app/ios/Runner/VoiceCallReporter.swift`, `AppDelegate.swift` (channel handler), `RunnerTests/VoiceCallReporterTests.swift` | M |
| 2 | Dart: keep `direct` as the single switch; add `Platform` parity test so iOS and Android agree on which calls are system calls | `client/packages/app/lib/src/features/voice/providers/voice_session_sync.dart`, `client/packages/platform/lib/src/call_lifecycle_channel.dart`, `client/packages/platform/test/call_lifecycle_channel_test.dart` | S |
| 3 | iOS voice channel session: pass explicit livekit `AudioSessionOptions` (apple category `playAndRecord`, options `allowBluetooth`, `allowBluetoothA2DP`, `defaultToSpeaker` optional, plus `mixWithOthers` or `duckOthers` per setting, mode `voiceChat` or `default`), and keep DM calls on the CallKit-activated session | `client/packages/rtc/lib/src/voice_session_core.dart` or a new `voice_audio_session.dart` in `client/packages/rtc/lib/src/` (new class with a host, not a mixin) | M |
| 4 | Android voice channel audio focus: use `AndroidAudioSessionConfiguration` with `focusMode: gainTransientMayDuck` (or `gain` for DM) and keep `inCommunication` mode only for DM, `normal` plus `media` usage is the alternative if echo cancellation still works (test) | same rtc file as item 3 | M |
| 5 | Settings: a "Let other audio keep playing in voice channels" control placed with the other voice audio settings, following the settings copy rules (a few words label, one short description) | `client/packages/app/lib/src/features/settings/` voice section, a new provider, `rtc` option plumb | M |
| 6 | iOS channel presence without CallKit: confirm the `audio` background mode alone keeps a muted or idle session alive, and decide whether to hold the session open when everyone is muted (App Store 2.5.4 wants real audio use) | `Runner/Info.plist` (already `audio`), `docs/decisions/0057-ios-background-modes.md` (amend) | S |
| 7 | Lock screen and notification controls for channel calls: iOS `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter` (mute, leave) as a media-style control, Android notification actions Mute and Disconnect on `CallForegroundService` | `Runner/` new Swift file, `CallForegroundService.kt`, `CallActionReceiver.kt` | M to L |
| 8 | Interruption handling: when a real phone call interrupts a non-CallKit session, the existing `AudioSessionObserver` in `VoiceCallReporter.swift` already forwards `interruptionNotification`; make `voice_session` reconnect the audio on `ended` (today CallKit handled the pause) | `VoiceCallReporter.swift`, `client/packages/rtc/lib/src/voice_session.dart` | M |
| 9 | Android DM only: keep `SlimmOngoingConnection`, but check it does not set the mode for channel calls; the foreground service type stays `microphone` and is correct for Android 14 and Play policy | `ActiveCall.kt`, `CallForegroundService.kt` (no change expected) | S (audit) |
| 10 | Hold music, sound clips and soundboard guard `category == .playAndRecord`; recheck they still work when the session is livekit-owned rather than CallKit-owned | `HoldMusicChannel.swift`, `SoundClipChannel.swift` | S |
| 11 | Docs: amend decision 0057, `docs/design/` call notes, and `docs/OPEN-QUESTIONS.md` (new device checks) | `docs/decisions/` new record (next free number) | S |
| 12 | Optional: show the caller name on the iOS ring. The seal blocks it today; Discord shows the caller on the CallKit screen because its payload is readable. Needs a server and relay design decision (a minimal name field, or a notification service extension-style key) | `crates/slimm-server/src/push/call_ring.rs`, push relay, `VoipCallHandler.swift` | L |

Rough total: one M-heavy iOS slice (items 1, 3, 8, 10), one M Android slice (item 4), settings and UI M, optional L items 7 and 12.

### Platform constraints that bound the design

- iOS PushKit: a VoIP push must be reported to CallKit before the handler returns.
  There is no way to receive a ring on a killed app without CallKit, so DM ringing keeps CallKit.
  Do not add any other use of VoIP pushes (guideline 2.5.4).
- iOS `audio` background mode is legitimate only for live audio, which a connected channel is.
  A channel that is connected but silent for a long time is the review risk; keep the session real.
- iOS, no CallKit means no system hold, no CarPlay, no AirPods mute button routing unless we add `MPRemoteCommandCenter` toggling.
- Android 14 (API 34): foreground service needs a declared `foregroundServiceType` and its matching `FOREGROUND_SERVICE_*` permission, and microphone type needs the `RECORD_AUDIO` runtime permission at start.
  The current manifest and narrowing logic already satisfy this.
- Android 15 and later: microphone-type foreground services cannot be started from the background and are time limited in some cases; keep starting it at join, in the foreground.
- Play policy: the `microphone` foreground service type must be user initiated and visible (it is: ongoing notification).
  `MANAGE_OWN_CALLS` is a normal permission and fine.
  `USE_FULL_SCREEN_INTENT` is restricted to calling and alarm apps, and our use for DM rings fits, but declare it in the Play Console.
- Dropping the Android voice-communication mode on channels risks echo or poor AEC; keep it unless a device test shows media mode plus WebRTC AEC is clean.

## 5. What needs a real device

All of this is unverified here, and no emulator covers it.

iOS (needs an iPhone, headphones, AirPods):
- Join a space voice channel, then check: no green call pill, no lock screen call UI, no Recents entry, orange mic indicator present.
- Start Spotify or Apple Music first, then join: music behaviour per setting (stop, duck, mix).
- Leave: music resumes if the session ends with `notifyOthersOnDeactivation`.
- Receive a real cellular call or FaceTime during a channel and during a DM call, and the recovery after it.
- Lock the phone for 10 minutes in a channel, with and without anyone speaking, and confirm audio continues.
- AirPods: quality (HFP versus A2DP), mic, and the double-press behaviour.
- DM call from a killed app: ring, answer, audio, hang up from the lock screen.
- Speaker versus earpiece default for a channel.
- Echo on the loudspeaker with mixing enabled.

Android (needs a Pixel or Samsung, ideally Android 14 and 15):
- Join a channel, background it, confirm the foreground service notification and audio continue.
- Music app playing first: does it pause or duck with the new focus mode.
- Bluetooth headset and car audio, HFP versus A2DP.
- Cellular call during a channel and during a DM call.
- DM ring on a locked phone, full-screen intent permission state on Android 14.
- Power saver and manufacturer battery restrictions killing the service.

## 6. Open points and risks

- Discord behaviour in section 2 is from general knowledge and needs a side-by-side check on a phone before the owner quotes it.
- The livekit defaults in section 1 were read from `livekit_client-2.13.1` in the pub cache; the repo pins `livekit_client: 2.13.1` in `client/packages/rtc/pubspec.yaml`, but the app uses a flutter_webrtc fork (decision 0078), so the effective native defaults should be confirmed by logging `AVAudioSession` category, mode and options during a call.
  The `AudioSessionObserver` in `VoiceCallReporter.swift` and the call diagnostics report may already surface it.
- Moving channel joins off CallKit gives up the strong background execution grant that issue 212 added.
  This must be proven on a device (lock, background, 10 minutes) before shipping, or the change trades a phone-call feel for dropped calls.
- Hold music and clip players refuse to run without a `playAndRecord` session, so item 10 matters for the existing soundboard and hold music features.
