# Video quality choices

Three independent choices, all stored on the device and edited in Voice settings.

## Where each one lives

- Screen share resolution (720p, 1080p, 1440p, 2160p) and frame rate (15, 30, 60 fps, and 120 fps with a hardware encoder): Voice settings and the screen share button's options menu.
  They are the only quality choices in that menu, because they are the only ones about the share.
- Camera quality (360p, 720p, 1080p): Voice settings and the camera button's options menu, which also holds the camera switch and the mirror setting.
  Both write the same setting, and a live camera restarts to pick it up.
- Watching quality (Max, Auto, Balanced, Data saver): Voice settings, and the quality chip on a share's control strip in the call.
  It caps the layer received, and the pixel size of that layer depends on what each sender publishes, so it keeps plain words instead of invented numbers.
  The row says in one sentence what the current pick changes (`receiveVideoQualityNote`): Max always takes the top layer, Auto follows tile size and the network, Balanced takes a medium camera layer and a full screen layer, and Data saver takes the smallest layer that still reads.
  Data saver asks for the lowest layer of cameras and of shares (960x540 for a share, which publishes only two layers); an enlarged or popped-out tile always gets the top layer.
  The setting is global, so the chip's menu is headed "Watching quality (all streams)" and a pick there changes every stream and camera, written through the same `receiveVideoQuality` setting Voice settings edits.

## The share's control strip

A share's stage in the call shows a strip along its top right edge: the stream volume (when the share has sound and the stage is at least 400 wide), the live quality chip, full screen, and a button for the tile's menu.
- It shows while a pointer is over the stage or keyboard focus is inside it, and for four seconds after a touch; an open menu or a volume drag holds it up.
  Hidden, it is not built, so nothing samples quality until it shows.
- The chip reads what is arriving now (for example `1080p 30`) from the call stats sampler, and opens the Watching quality pick.
  Your own share has no chip, since there is nothing received to measure.
- The strip sits beside the stage's double-click target, so a double press on one of its buttons never enters full screen.
- Everything on the strip is also in the tile's context menu, which a long press opens on touch.
- Full screen has its own strip along the bottom: the share's volume (a remote share with sound), mute and deafen.
  Leave is left off on purpose, since it is one tap from a video you are only watching.

## Screen share bitrate ceiling

The ceiling is a pure function of the pair, in `ScreenShareQuality.bitrateTable`.
It reaches the encoder through `VideoPublishOptions.screenShareEncoding` (see `screen_share_publish.dart`); capture params alone never set the encoder's bitrate or frame rate, so before this the 30 and 60 fps picks published whatever LiveKit's width-based preset said (as low as 5 fps).
Bits per second:

| | 15 fps | 30 fps | 60 fps | 120 fps |
|---|---|---|---|---|
| 720p | 2.5M | 5M | 7.5M | 11M |
| 1080p | 4M | 8M | 12M | 18M |
| 1440p | 8M | 16M | 24M | 36M |
| 2160p | 15M | 35M | 50M | 50M |

- 120 fps is about 1.5x the 60 fps cell (2160p is held at the 50M top).
  It is offered only on desktop with a probed hardware encoder and acceleration on, and only when the space bitrate cap is at least the same size's 60 fps cell; anywhere else a saved 120 fps share publishes at 60 (`clampShareFrameRate`).
  What a capture source really delivers at 120 fps has not been measured yet.

- Raised on 2026-11-06 at the owner's request: "up the bitrate to what most people use for the best quality ... then drop it to sensible quality where no one can tell the difference".
- Each cell sits at the published recommended upload bitrates for game and video content (about where more bits stop being visible for H.264), nudged up because libwebrtc's real-time VP8 needs a little more for the same picture.
  The old table (anchored on LiveKit's 2M at 720p30 and 5M at 1080p30) smeared on motion.
- 50M is the top. These are ceilings: congestion control sends less on a slower upload, and a share also publishes a half-size simulcast layer.
- Cameras rose the same way: 0.6M at 360p, 2.5M at 720p, 4.5M at 1080p (LiveKit's presets were 1.7M and 3M).

Measured the same day with a scripted publisher and viewer on prod, the viewer shaped in a VM (`tc netem`):

- An average home download (about 80 ms round trip, 1% loss, 20 Mbit) watching 720p60, 1080p60 and a 720p30 camera received 58 to 62, 52 to 59 and about 30 fps at full size.
- A 5 Mbit upload sends 720p60 at about 60 fps but 1080p60 at about 4 fps, even with `balanced`: the top simulcast layer keeps its size and starves, and a viewer with a large tile keeps asking for it.
  On a typical home upload 720p60 therefore looks better than 1080p60.

## Frame rate of every layer

A camera publishes up to three simulcast layers (two for the 360p data saver), and a viewer receives the one that fits its tile, so most remote cameras arrive on a lower layer.
Those layers are `cameraSimulcastLayers` in `video_publish_options.dart`: 320x180 at 200 kbps and 640x360 at 600 kbps, both at 30 fps.
LiveKit's own presets for them run at 15 and 20 fps, which capped every grid tile at 20 fps and every thumbnail beside a share at 15, whatever the link and the sender could do (owner report, 2026-12-05).
The 360p budget matches the data saver camera, and the 180p one is libwebrtc's own ceiling for that size at 30 fps.
A weak link still loses layers from the top, so it keeps 30 fps at a smaller size, as `maintainFramerate` intends.

A share's lower layer is half its size at the tier's frame rate, which LiveKit already does.

## Desktop share capture rate

The libwebrtc build the flutter_webrtc fork downloads (`rtc_desktop_capturer_impl.cc` in `Slim-m-org/libwebrtc-wrapper`) schedules each capture so that the capture and conversion time is part of the frame interval, not added to it.
Upstream waits a whole 1000/rate ms after each capture, so asked for 30 it delivers about 1000 / (33 + capture time).
The app asks for the tier's rate on every platform and the fork starts the capturer at that rate, at most 60 (`CapturerRate`).
The capturer truncates its interval to whole milliseconds, so it runs a little fast, and the share limiter drops the frames above the tier's rate as they arrive, before they are scaled, copied or encoded (`FrameRateGate`).

Measured on 2026-12-07 with `capture_rate_bench` (the capturer alone, no encoder) on a private 1920x1080 Xvfb showing a moving 60 fps pattern, on a dev box at load 20, for 12 s:

| Case | Capturer fps | Kept fps | CPU per kept frame |
| --- | --- | --- | --- |
| Upstream loop, asked for 30 | 27.4 | 27.4 | 2.5 ms |
| Upstream loop, asked for 60 | 49 to 52 | 49 to 52 | 2.3 to 3.0 ms |
| Deadline loop, asked for 60 for a 30 fps share (the old 2x) | 62.1 | 30.0 | 5.1 ms |
| Deadline loop, asked for 30 for a 30 fps share | 30.1 | 30.0 | 2.4 to 3.5 ms |
| Deadline loop, asked for 60 for a 60 fps share | 62.0 | 60.0 | 2.9 ms |

## Measuring frame rate

Measured on 2026-12-05 on slim-beta, in a busy dev box (load 50 to 80 on 32 threads):

- Web: three headless Chrome sessions in one call, each with a 1280x720 30 fps camera (`--use-file-for-fake-video-capture` with a y4m made by ffmpeg `testsrc2`, and `--use-fake-device-for-media-stream=fps=30`, since the fake devices default to 20 fps).
  `RTCPeerConnection` is wrapped before joining so `getStats` can be read through `eval` on both sides: `outbound-rtp` per rid, its `media-source`, and `inbound-rtp`.
- Native: the Linux release build with `--dart-define=SLIMM_VOICE_HARNESS=true` sharing `--voice-harness-share=1080p30` on an Xvfb screen (from the `slimm-xvfb` container, with `--ipc host` so MIT-SHM works) showing a moving `testsrc2`, with its own home, session bus and PipeWire, run alternately before and after, with and without a raised `CPUWeight` on its user scope.
  The harness prints the sender's layers; the web sessions read what arrives.

| Case | Before | After |
| --- | --- | --- |
| Remote camera in a three-camera grid (360p layer) | 20 fps | 30 fps |
| Camera thumbnail beside a share (180p layer) | 15 fps | 30 fps |
| Sender camera source while only the low layers are wanted | 20 fps | 30 fps |
| Native Linux 1080p30 share, 1920x1080 | 18 to 23 fps | 24 to 30 fps |
| Native Linux 1080p15 share | 12 to 13 fps | 14 to 16 fps |
| Web 1080p30 share | 30 fps | 30 fps |

In the busiest minutes the same native share ran with `qualityLimitationReason` `cpu`, and `balanced` published the 1080p tier at 1280x720 and 17 to 18 fps: a share that a viewer sees as "720p" at a low rate is a sender that cannot keep up, and the call stats summary of that sender says so.
The quality chip read "1080p 29" while `getStats` said 27 to 28, so it reports what arrives.

## Never above the source

A share is never published above the screen it captures or the space ceiling.
Once the track starts, the size of its first frame is read (`screen_share_source_size.dart`) and `fitScreenShare` picks the largest tier whose height fits the source, the ceiling and the chosen tier.
The layers and the top bitrate come from that tier, so a 1080p screen with 2160p picked publishes at the 1080p bitrate (5.0M at 30 fps), not 10M.
The frame rate is kept.
Voice settings says "Larger than your screen" under a resolution above every display here.
A window share is not handled separately: windows are shareable on Windows and macOS but not on Linux, and a window's size comes through the same first-frame read.

## Degradation preference

When the uplink cannot carry what was asked, the encoder gives something up.
A camera keeps its frame rate and drops resolution (`maintainFramerate`), so motion stays smooth.
A screen share uses `balanced`, which lowers size and frame rate together when the machine or the link cannot keep up.
That was chosen on purpose in #2270, replacing the sharer banner that asked people to change a setting; the SDK default for a share would be `maintainResolution`.
Both are set through `VideoPublishOptions.degradationPreference` in `video_publish_options.dart`.
There is no user-facing motion or text mode yet.

## Call stats

Troubleshooting has a Call stats row.
Open during a call, it shows the last minute of each person's audio, then every camera and screen share track.
Video is sampled with `getStats`: remote tiles every 2 s, our own published tracks every 5 s.
It shows size, frame rate, measured and target bitrate, codec and implementation, the quality limitation reason, freezes, dropped frames, loss, jitter and the network path.
Sampling runs while the panel is open, while a viewer watches remote video, while we publish a camera or share, or while "Log every sample" is on.
Nothing is uploaded.

The debug log gets one `[call-stats]` line per track every 30 s, so the 200-entry ring keeps the rest of the call.
"Log every sample" writes each sample instead, which is for a short capture.
When a track ends, one `[call-stats] summary` line is logged at info level: seconds per quality limitation reason, mean sent frame rate and bitrate per layer, the encoder, keyframe requests, freezes for a received track, and the time to the first frame.
The time to the first frame is read from samples, so it is only as precise as the sample interval (5 s for our own tracks).

## Copy call diagnostics

Troubleshooting also has a Copy call diagnostics row.
It copies one block of text: the app version and platform, the selected microphone and speaker, the join timings, the network path, the latest `[voice-health]` lines and the latest `[call-stats]` line per track plus any share summaries.
The numbers are kept apart from the debug log, so a busy log cannot push them out.
They stay until the next call starts, and the block says whether a call is active or it shows the last one.
It holds no tokens, addresses or message content, and it is run through the same redaction as the debug log.
A person's display name appears in the per-person audio lines.

## Migration

The old value was one of `smooth`, `balanced`, `crisp` under `slimm.voice.screen_share_quality`.
It is read as 720p60, 1080p30 and 1440p15, and the next write replaces it with an id such as `1080p30`.
An unknown value falls back to 1080p30.
