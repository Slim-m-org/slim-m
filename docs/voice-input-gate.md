# Microphone input gate

Owner report, 2026-10-13: "voice activity is not very accurate, its delayed also mics are picking up everything".

Two separate problems hide in that sentence.
The speaking ring was the SFU's `isSpeaking`, which LiveKit reports on a 500 ms interval with two intervals of smoothing, so it lagged by up to a second.
And nothing stopped quiet sound from being sent: echo cancellation, noise suppression and auto gain control were on, but the old "Voice activity sensitivity" slider only filtered the ring, never the audio.

## What runs where

The gate lives in slim-m's flutter-webrtc fork, in `common/cpp/src/flutter_input_gate.cc`, as one stage of the capture chain.
libwebrtc's audio processing module accepts one capture post-processing step, which runs on every 10 ms frame after AEC, NS and AGC.
The same chain runs on Linux, Windows, Android, iPhone and in a browser; see "Phones and the browser" below for how it gets there on each.
The gate measures each frame's RMS level in dBFS and, when the frame is below the threshold and has been for longer than a 300 ms hold, replaces it with silence through a 60 ms fade.
Opening takes a 5 ms fade.
The audio leaves the gate two frames (20 ms) behind the decision, so the gate is already open when the frame that opened it comes out and a soft start of a word is kept: a synthetic fricative at -45 dBFS leading into a vowel keeps about 83% of its last 20 ms, against none without the delay.
That costs 20 ms of capture latency, with the gate on or off, so the delay never changes when the gate is toggled.
Once open, frames up to 5 dB under the threshold still keep it open, so a word fading out does not flutter the gate at the line.
Silence is not cheap on the wire now that DTX is off: a closed gate sends about 5.7 KB a second of payload (66 kbps with headers), and DTX would cut that to about 140 bytes a second but brings back clipping on tones, so it stays off (docs/research/voice-idle-bandwidth-2026-11-02.md).

It also tracks voice detection (above the threshold within the hold) whether or not it is silencing, and keeps a meter.
The meter is the loudest 10 ms frame since the app last asked, so it is the same per-frame level the threshold is compared with: after the platform's noise suppression and rnnoise, before the gate.
An earlier meter fell 1.5 dB a frame from its last peak, which kept the bar over the line for up to 160 ms after a single keyboard click that the gate had already ignored.
The settings bar fills in the accent colour while the gate is open and in a neutral one while it is closed, because the hold keeps the gate open for 300 ms after the bar drops below the line.
With Strong on, the gate also reads rnnoise's speech probability: it opens at once when speech is likely (above 0.6) and the level is over the threshold, otherwise only after the level stays 15 dB over the threshold for two frames, so a single keyboard click does not open it; the hold drops to 100 ms when speech is unlikely.
The app reads both through `getInputGate` (`InputGateMonitor` in `slimm_rtc`), at 50 ms while a meter is on screen and slower, or not at all, otherwise (see Resource use).
While the mic is open it is read at least every 100 ms, and the local speaking ring follows that voice state directly; the SFU's flag lags it and only matters for the remote rings.

## Settings

On a host with the gate, Voice settings shows the microphone meter with the threshold as its draggable line ("Input sensitivity", stored as `slimm.voice.input_threshold_db`, default -50 dBFS).
Push-to-talk turns the silencing off, since the key already decides when you are heard; the meter and ring keep working.
macOS, and a browser without AudioWorklet or WebAssembly, keep the old indicator-only slider.

## Measuring it

A probe that publishes the mic into a local `livekit-server --dev`, toggles the gate and reads both `getInputGate` and the sender's `media-source` level showed: gate closed, sent level 0.0000; gate open, sent level unchanged; gate off, the meter and voice detection still working.

## Evening out loud sounds

Owner, 2026-10-13: "handling harsh noises ... some sort of mic compression might be nice".

The capture step is a short chain (`flutter_capture_chain.cc`): the gate first, so its meter and threshold see the level you actually speak at, then `flutter_voice_dynamics.cc`.
That stage is a compressor on the RMS level (threshold -14 dBFS, 4:1, 6 dB soft knee, 10 ms attack, 150 ms release) followed by a limiter with an instant attack, a 60 ms release and a -1 dBFS ceiling.
The threshold sits above speech that auto gain control has already levelled, so normal talking passes through; a shout is pulled down and no sample leaves above the ceiling.
libwebrtc's own AGC2 limiter would have been the first choice, but the prebuilt only exposes this custom processing hook, not the processing config.

It runs on the speaker's device, so it costs the server nothing.
"Even out loud sounds" in Voice settings turns it off (`slimm.voice.even_out_loud`, on by default); it is sent as `dynamics` on the same `setInputGate` call, which an older native build simply ignores.

Since 2026-11-02 the same stage also levels the microphone while Strong or Strongest runs (decision 0103).
libwebrtc's auto gain sits before the suppressor and lifts a quiet chewing or swallowing sound by more than it lifts speech, into the band rnnoise keeps, so under Strong the capture opens with auto gain off and the chain lifts speech itself: towards -20 dBFS, by at most 12 dB, adapting only after five consecutive frames rnnoise is at least 80% sure are speech, up at 2 dB/s and down at 10 dB/s.
A sound in a pause leaves at the gain the voice earned and never a higher one.
It is sent as `levelAfterSuppression` on `setInputGate`, and `getInputGate` reports `levelerGainDb`.
Standard keeps libwebrtc's auto gain, so the "after AEC, NS and AGC" above holds there; under Strong the chain runs after AEC only (since 2026-12-29, see below).

Measured with the stage compiled on its own and fed 48 kHz frames:

| Input | In RMS / peak (dBFS) | Out RMS / peak (dBFS) |
|---|---|---|
| Normal speech | -26.0 / -18.7 | -26.0 / -18.7 |
| Loud speech | -20.0 / -12.7 | -20.3 / -13.1 |
| Recorded speech (e2e fake voice) | -19.6 / -8.6 | -20.8 / -9.7 |
| Shout | -8.0 / -0.7 | -15.9 / -8.7 |
| Full-scale square wave | 0.0 / 0.0 | -10.5 / -1.0 |
| 5 ms full-scale plosive | - / 0.0 | - / -1.0 |

It used about 0.05% of one core.

## Strong noise suppression

libwebrtc's own suppressor handles steady hiss well but lets keyboards, fans and room noise through.
"Strong" runs rnnoise 0.2 (xiph, BSD-3-Clause, vendored in the fork under `third_party/rnnoise`) first in the capture chain, so the gate and its meter see the cleaned signal.
It works on 480-sample frames, one 10 ms frame at 48 kHz, so a capture at any other rate (8, 16, 32 or 44.1 kHz, as Bluetooth hands-free headsets deliver) is resampled to 48 kHz for it and back, which costs well under 3 ms of delay; mono and stereo are both handled.
The client reads that flag on every poll; once Strong is the effective choice in a live call with the mic unmuted and it has read false for about 2 s of polls (whatever the rate), the settings row shows "Strong isn't running on this mic.", and hides it after 0.5 s of active polls in a row. Since the plugin resamples, that now points at a plugin or device problem rather than the sample rate, and the debug log records it.
Since 2026-12-29 libwebrtc's own noise suppression is off while Strong or Strongest runs, except on phones (decision 0177).
It ran in front of our filter and spoiled its work: what it left of a chewing or typing sound no longer looked like noise to rnnoise, and it cut into clean speech.
`AudioDeviceSwitching.effectiveProcessing` is the one place that decides it, for noise suppression and auto gain alike, and the log line `voice-ns: capture options` says "ns off: the chain filters" when it applies.
Going from Standard to Strong or back therefore reopens the capture once, inside the running call; Strong to Strongest does not, and neither does a member who turned both libwebrtc filters off.

Nobody is left with no suppression by a filter that does not run.
When neither rnnoise nor DeepFilterNet has run for about 2 s of open microphone, or the gate stops answering, `VoiceInputGate` reopens the capture once with libwebrtc's suppression and auto gain back on.
Only readings with sound in them count: before the first frame no filter can run, and silence has nothing to filter, so a slow Bluetooth microphone, a slow connection or a quiet room never causes a reopen.
The fallback holds for the rest of the call and for the next one, until the choice is changed or the filter is seen running again.
What stays open is that first moment: about 2 s of unfiltered sound in the first call on a device where the filter fails.

libwebrtc resolves each filter on its own (`media/engine/audio_processing_controller.cc`, m150), so turning noise suppression off leaves the echo canceller as it was, on every host but Apple's.

| Host | libwebrtc suppression under Strong or Strongest | Echo canceller |
|---|---|---|
| Linux, Windows | Off while our filter runs; both are libwebrtc's software. | Stays on. |
| Android | Unchanged until somebody has tried it on a phone: switching it off takes the phone's built-in suppressor with it, and a phone is often used on loudspeaker. | Stays on, the phone's own or libwebrtc's. |
| iPhone | Unchanged. Apple's voice processing does echo and noise as one unit, and asking for no suppression makes libwebrtc drop the whole unit for its software echo canceller. | Stays Apple's. |
| macOS | Unchanged: no capture chain, so Strong does nothing there. | Stays Apple's. |
| Browser | Asked for off, also for a microphone chosen by id (`MicCaptureOptions`; livekit_client sends such a browser no filters at all). Checked in Chrome with `getSettings`; Firefox and Safari decide for themselves. | Stays on. |

Measured on its own with the e2e fake voice and added white noise: about 0.7% of one core (generic C, no SIMD dispatch), noise alone 30 to 37 dB quieter, speech level unchanged within 0.5 dB.
It adds about 1.4 MB to the desktop plugin.

Voice settings offers "Standard" and "Strong" (`slimm.voice.noise_suppression`), with a small "Default" beside the one the Space uses.
A member who has not chosen is saved as `space` and follows `space_settings.strong_noise_suppression` (migration 0109), which a server manager sets on the Calls page of Space settings and every client reads from `/version`; it is off unless an admin turns it on.
Picking the marked choice saves `space` again; no picker lists a row for it.
Until the server has said what the default is nothing is marked, and a pick is saved as itself.
No event announces that setting, so a call rereads it when it starts and then every minute, and a member who is following switches live; a failed read keeps the last known value rather than falling back to Standard.

## Strongest noise suppression

"Strongest" runs DeepFilterNet 3 (libDF 0.5.6 through tract, MIT or Apache-2.0, the model embedded in the library) in the same capture step, on Linux and Windows.
It removes much more than rnnoise of typing, door slams, music and fans; see `docs/research/deepfilternet-evaluation.md` for the numbers, what it does not fix (barks, babble) and the cost.
The fork builds it with cargo into a static library (`third_party/dfn`), so a desktop build needs a Rust toolchain; without cargo the build warns and Strongest runs as Strong.
Windows ARM64 is built without it for the same reason: tract's assembly kernels were not checked there.
The model is loaded only when Strongest is chosen and freed when another choice is made, both on a worker thread, never the audio or platform thread.
Loading takes about 50 to 60 ms and 48 MB, and rnnoise alone runs until the model is ready.

DeepFilterNet turns down the first words after a quiet spell, so rnnoise keeps running beside it.
Its speech probability still feeds the gate, one frame late to match DeepFilterNet's extra frame of delay.
When the probability stays above 0.5 for five frames after 200 ms without it, the output is rnnoise's for 200 ms from the word start, fading back over 100 ms, and half rnnoise's while the speech goes on; both only where DeepFilterNet is at least 2 dB under rnnoise on a frame louder than -50 dBFS.
That took the clipped word starts on the evaluation material from 55 of 168 to 6, against 2 for rnnoise alone.

If the model is missing, fails to load or returns a bad frame, rnnoise keeps running alone, so a call never has less suppression than was chosen.
`getInputGate` reports `strongestNoiseSuppression` (DeepFilterNet processed the last frame) beside `strongNoiseSuppression`; with Strongest chosen the settings note "Strongest isn't running on this mic." follows the first, after the same 2 s of polls.
`setInputGate` takes `strongestNoiseSuppression`, which an older native build ignores.

Voice settings offers Strongest as a third choice, only where the host can run it (Linux and Windows); the Space default stays Standard or Strong, because the server setting is one boolean.
A saved Strongest on a host that cannot run it is Strong.
The picker is a select row (a sheet on a phone), because four choices wrap in a segmented row at 390 px wide.

## Studio

"Studio", beside the noise suppression choices on Linux and Windows, turns every stage above off and libwebrtc's filters with them, and sends 192 kbps in Opus's music mode (decision 0185).
It is saved on its own (`slimm.voice.studio`), so the other choices are as they were when it is left.
The chain still runs and keeps its 20 ms delay; no stage changes a sample.

## Phones and the browser

Since 2026-11-22 the capture chain (Strong, the gate, the dynamics and the leveler) runs on Android, iPhone and in a browser as well, from the same `common/cpp` sources, so every choice in Voice settings means the same thing everywhere.
Strongest and the raw mic sample stay on Linux and Windows: DeepFilterNet needs a Rust cross build per phone ABI, 48 MB and about 2% of a desktop core, and the picker only offers it where it runs.
The fork exposes the chain through a small C interface (`flutter_capture_chain_api.h`) that each host calls; desktop keeps calling the stages directly.

| Host | Where the chain runs | Notes |
|---|---|---|
| Android | libwebrtc's capture post-processing hook (`ExternalAudioProcessingFactory` in the webrtc-sdk build the fork pins), through `CaptureChainProcessing` and a JNI library | The hook hands over libwebrtc's own first-channel buffer, so the chain edits what is sent without a copy. |
| iPhone | `RTCDefaultAudioProcessingModule`'s `capturePostProcessingDelegate`, through `CaptureChainProcessing` | The same hook LiveKit's own noise filter uses; built in CI only. |
| Browser | An AudioWorklet running `capture_chain.wasm` between the microphone and the track LiveKit publishes | Needs AudioWorklet and WebAssembly (any current browser in a secure context); otherwise the old indicator-only slider. |

Android's APM processes at 32 kHz at most, and the emulator's microphone delivers 16 kHz, so the chain runs on resampled frames there exactly as it does for a Bluetooth headset on desktop.
`logcat -s CaptureChain` prints a line when a capture starts, when the stages change and on the first frame after either, with whether rnnoise ran.

In the browser the worklet gets the microphone in 128-sample blocks and hands the chain 10 ms frames, which adds 448 samples (9.3 ms at 48 kHz) of framing on top of the gate's 20 ms lookahead.
`LocalTrack.restartTrack` in livekit_client 2.13.1 gives the sender the raw capture before it sets the processor again, so the processor puts its own output back on the sender after every restart.
Releasing a muted microphone stops the worklet's output track too, and with nothing attached the audio context is suspended.
The wasm is built in the fork (`web_capture_chain/build.sh`, Emscripten in a Docker image pinned by digest) and committed there; fork CI rebuilds it and fails if the committed file differs.
`tool/fetch_web_assets.sh` copies it and the worklet from the pinned fork into `web/` before a web build.

Measured on 2026-11-22:

| What | Result |
|---|---|
| Browser, Standard against Strong, e2e speech-over-fan WAV at the listener (`e2e_voice_noise_chain.py`) | noise floor -49.8 dB against -76.1 dB (26.3 dB more removed), speech -16.3 dB against -15.8 dB |
| Browser, Strong with the gate at -50 dB | floor -112.6 dB between phrases, speech within 0.1 dB of ungated |
| Browser CPU, the worklet in V8 (node, same engine), 20 s of 48 kHz audio | 0.27% of one core without Strong, 1.16% with it (Ryzen 9 9950X3D); the plain C build of rnnoise took 3%, rnnoise's x86 vector path lowered to wasm SIMD brings it down |
| Android emulator (API 35, x86_64) | the library loads, the chain initializes at 16 kHz on the mic test, and rnnoise reports running once Strong is chosen; the meter reads the chain's level ("Below the line, not sent") |

Not measured: CPU on a real phone (the emulator runs a debug build on a desktop core, so its numbers say nothing), and anything on an iPhone.

## Automatic sensitivity

Owner, 2026-10-14: "option to automatically determine input sensitivity".

"Automatic sensitivity" in Voice settings (`slimm.voice.input_threshold_auto`, off by default) hands the threshold to `NoiseFloorEstimator` in `slimm_rtc`.
It reads the same 50 ms level readings as the meter, takes the 20th percentile of the last 12 s as the noise floor, and keeps the threshold 12 dB above that, clamped to -60 to -38 dBFS.
When the 90th percentile stands 12 dB or more above the floor the window holds speech, and the threshold is also kept at least 24 dB under that speech level, so a loud talker is not left with a line far under their voice.
Digital silence counts as a quiet reading: under Strong and Strongest the pauses are silent, and leaving them out made the speech look like the floor.
A window of nothing but silence (a muted or dead device) reads as nothing: the threshold holds where it was, and nothing restarts or switches the mic.
It rises at most 3 dB a second and falls at most 1 dB a second, and waits for 3 s of readings before moving off the manual value.
The slider then shows where the threshold is but cannot be dragged; turning Automatic off keeps the last value as the manual one.
The line is polled at 50 ms whenever Automatic is on and the mic is open, so opening Settings (which raises the rate for the meter) does not change where it lands.
The line it learns is saved as the manual value while Automatic is on, in a call and in the Settings preview, so the preview and the next call start from the same place instead of from a stale one.
It is off by default because the estimator has only been checked on synthetic levels, and an existing user who never touched the slider cannot be told from a new one.

### Measured on synthetic speech and noise

espeak-ng sentences (four voices, 48 kHz) at 22, 30 and 40 dB under full scale, over five noise scenes (quiet room, fan, keyboard, others talking, fan and keyboard), through the real `NoiseFloorEstimator` at the real poll rate.
Standard is the raw level, Strong is rnnoise, Strongest is DeepFilterNet alone (an approximation of the real blend).
The gate is modelled as level-only with 300 ms hold and 20 ms lookahead; the native voice detector is not modelled.
Noise open is the share of non-speech time more than a second from speech where the gate is open; a clipped start is a word that loses more than 30 ms.
The first 20 s are left out of the noise-open figure; the figures are means over scenes and speakers, at a 50 ms poll.

| Suppression | | Threshold | Noise open | Clipped starts | Mean lost |
| --- | --- | --- | --- | --- | --- |
| Standard | before | -49.0 dB | 18.3% | 20.8% | 19.6 ms |
| Standard | after | -44.5 dB | 14.0% | 20.8% | 19.8 ms |
| Strong | before | -38.1 dB | 1.9% | 63.9% | 63.8 ms |
| Strong | after | -50.4 dB | 6.5% | 22.8% | 19.1 ms |
| Strongest | before | -42.8 dB | 1.3% | 56.4% | 93.8 ms |
| Strongest | after | -53.1 dB | 6.4% | 19.5% | 23.4 ms |

What the numbers showed:

- Under Strong and Strongest the old line sat at about -40 dB even in a quiet room, because the silent pauses were skipped and the window held mostly speech. It clipped more than half of all word starts, which is why a soft voice was cut. That was the real problem.
- Counting those pauses brings the line down to where the voice is. Strong and Strongest let more background noise through than before in this model, because the old line was above most speech and noise alike; the real gate also closes on rnnoise's voice detector at those levels, which the model leaves out, so the owner's own mic is the check for that.
- Standard gets less noise at the same clipping.
- Keyboard and other people talking stay open about half the time on a level gate at any setting; only a voice detector can tell them from speech.
- The poll rate (50 ms with a meter, 100 ms without) moved the line by about 1 dB before, because each reading is the loudest frame since the last poll; it is now always 50 ms with Automatic on.

## Choosing a microphone

The picker stores the device id (the PulseAudio/PipeWire source name) in `slimm.voice.audio_input_device_id`.
A join passes it as `sourceId`, and the fork's `GetUserAudio` maps it to an ADM index and calls `SetRecordingDevice`.
A change mid-call went through livekit_client's `Room.setAudioInputDevice`, which on desktop only sets the native recording device and the room default.
The published track kept its own old `deviceId`, so any restart of it (unmute, push-to-talk, since capture stops on mute) reopened the previous microphone.
`AudioDeviceSwitching.switchLiveInput` now also calls `LocalAudioTrack.setDeviceId` on every published microphone track, which restarts it on the new device.

## How fast remote rings move

Remote rings come from LiveKit's active-speaker updates.
Measured on 2026-10-13 against `livekit-server` 1.10.1 with LiveKit's Python SDK, one participant switching between silence and a -20 dBFS tone in real time and another timing `active_speakers_changed`:

| `audio` config | start talking to lit | stop talking to clear |
| --- | --- | --- |
| defaults (500 ms, smoothing 2) | 190-610 ms | 700-910 ms |
| `update_interval: 200`, `smooth_intervals: 1` | 30-215 ms | 690-750 ms |
| `update_interval: 100`, `smooth_intervals: 1`, `min_percentile: 20` | 50-120 ms | 140-210 ms |

The last row is what `docker-compose.voice.yml` ships, with `active_level: 45` on top of it (see below).
Clearing that fast would flicker between words, so the client keeps a ring lit for 300 ms after the SFU drops it (`SpeakingHold` in `slimm_rtc`); the local ring on a host with the input gate already has the gate's own hold and skips this.

### How quiet a voice still lights a ring

A packet counts as speech when it is louder than `active_level` (in -dBov, LiveKit's default 35).
Measured on 2026-11-15 by `e2e_voice_activity.py`: one browser captured the same speech-shaped voice at falling levels, and another sampled what it heard and whether the ring was lit every 100 ms.
The browser's auto gain lifts most of it back up, so only the softest voice that was still plainly heard got near the threshold.

| voice captured at | heard at | lit at `active_level` 35 | lit at 45 |
| --- | --- | --- | --- |
| -6 to -40 dB | -15 to -18 dB | 99-100% | 100% |
| -50 dB | -25 dB | 91% (54% at LiveKit's default timing) | 100% |
| -60 dB | -54 dB | not counted as audible | not counted as audible |
| fan-like hiss, no voice | -49 dB | 0% | 0% |

The e2e stack runs the same `audio` block as `docker-compose.voice.yml`, and `test_e2e_stack_script.py` fails if they drift apart.
Remote rings also ignore the listener's own Voice activity sensitivity; that slider only changes your own ring.

## Level outside a call

Owner, 2026-10-18: the setup step and Voice settings said "Join a voice channel to see your level here", and a Reset microphone row asked the user to repair a mic by hand.
libwebrtc only runs its audio processing (and so the gate and its meter) while a track is being sent, so a plain `getUserMedia` track has no level to read.
`LoopbackMicSource` in `slimm_rtc` therefore sends the track to a second peer connection in the same process and mutes what arrives, so nothing plays.
Wherever the capture chain runs the level is `getInputGate`, the same post-suppression reading a call shows (a browser sends the preview through the worklet for it); on macOS it is the sender's `media-source` `audioLevel`, which is not gated or run through rnnoise.
`MicPreviewController` opens it while a screen holds it (`MicPreviewHold`, which lets go when a route covers the screen), a call is not connecting or connected, and the app is focused, and closes it the moment any of those stops.
Changing the microphone picker restarts the preview on the new device.
This path has been unit and widget tested against fakes; it has not been run on real hardware.

## Dead-mic recovery

There is no Reset microphone row.
A lost track, an unplugged chosen microphone, a new system default (when the capture follows the default) and a capture whose sample counter stands still for 5 s while unmuted each reopen the capture with a backoff (`MicRecovery`, `MicStallWatchdog`).
Silence is never evidence of a dead microphone: a gated or virtual source sends exact zeros whenever its owner says nothing, so the level restarts nothing and switches nothing.
The only sign of life is the capture counter (`totalSamplesDuration` of the media source), read every 1.5 s on any host that reports it.
A host that reports none gets no automatic restart for a stall, rather than a wrong one from the level.
In a browser the sender's track is the capture chain's worklet output, whose counter keeps moving while the audio context runs, so a stalled browser microphone is not caught by this check; an ended one still is.
When the level reads the floor for 2 minutes while the counter advances, one log line says so and nothing else happens.
Only when recovery gives up does the mic button say "Microphone unavailable, tap to retry", through the existing inline call surface; the mic menu lists the other devices, and nothing switches by itself.
The fallback to another device (`MicFallback`, on by default) runs only when recovery cannot reopen the mic and the chosen device is gone from the device list.
It is never started by silence or by a stalled counter on a device that is still listed.
A candidate is kept when its capture counter moves after a short settle, whatever level it sends.

### Why a replaced capture is freed only after the call

On Linux and Windows the prebuilt engine can lock up for good when a microphone source is freed while the recording runs.
Its `LocalAudioSource` destructor takes the source's lock and then the transport's, while the capture thread takes them the other way round for every 10 ms of sound, and the window's thread waits on the free.
Every restart of the microphone in a call did that, because livekit's `replaceTrack` drops the last reference with the new capture already recording.
So `holdCapture` moves the freeing to the session's `ReplacedCaptures` before livekit stops or restarts a capture, and the teardown frees them once the room is gone, or the drop does when the server ends the call.
The drop does it before the call reads as failed, because the level in Voice settings may record from then on.
A held capture costs a copy of one 10 ms frame each time and nothing else.
The cure belongs in the engine; the workaround can go once it is there.

### A full reconnect while muted

After a full restart of the connection livekit publishes again what the call had, and publishing a track opens the device even when the track is muted.
Until 2026-12-26 the device therefore recorded again under a muted button; what went out was digital silence, measured on Linux, and the media server passes nothing on for a muted track.
Now `MutedMicRestart` unpublishes a muted microphone when the restart has reached the server, before livekit publishes again, and once more when one lands anyway because the mute came in between.
The same goes for a mute that lands after a publish but before its first sound: the engine closes the device at the mute of a sending track, and would open it for this one a moment later.
The next unmute publishes a fresh track, as after joining muted.
An unmute that comes before livekit has published again waits for that (`RestartWait`): a track published just ahead of it is asked for twice, and the unanswered second request took it off the call ten seconds later.
The wait lasts as long as the engine works on the restart, and at most five seconds more for the republish, because one that failed is never announced.
Push to talk is left alone: it holds the device open by design, silenced.
A mute also silences the capture directly, because livekit's own mute waits behind a running publish.

## Resource use

Owner, 2026-10-18: "make sure we arent loading those mic indicators and meters when they are not in focus or not needed".
Everything that samples, captures or animates for a level runs only while something on screen needs it and the app is focused; a call keeps only the reads its safety nets need.
The shared signal is `levelDisplayHoldsProvider` (a count of mounted meters, from `LevelDisplayHold` and `MicPreviewHold`, which ignore a covered route via `TickerMode`) together with `appLifecycleProvider` being `resumed`.
`listenLevelDisplayed` listens to those two notifiers directly and tells the session `setLevelDisplayed`.
It must not go through a derived `Provider`: those refresh on a frame, and frames stop while a window is hidden, so a derived "focused" flag kept the old value exactly when the window was minimised.

| Loop | Runs when | Before | After |
| --- | --- | --- | --- |
| Out-of-call preview capture, loopback peers and `getInputGate` poll (`MicPreview`) | a screen holds it, its route is shown, no call is connecting or connected, app resumed | 50 ms; also kept running under a covered route and, minimised, until the next frame | 50 ms; closed (OS mic indicator off) on blur, minimise, background, a covered route, a call, or leaving the screen |
| In-call gate poll, a meter mounted and shown | dock level bar (mic on), Voice settings meter, setup meter, app resumed | 50 ms always | 50 ms |
| In-call gate poll, nothing displayed, mic open | a call is connected, unmuted | 50 ms always | 100 ms (your own speaking ring, the quiet log line and the Strong note read it); 50 ms while automatic sensitivity is on |
| In-call gate poll, nothing displayed, mic muted or closed | a call is connected | 50 ms always | none: no reading has a consumer (the quiet note and the Strong note only watch an open mic) |
| Sender level poll for the quiet log line (hosts without the gate) | a call is connected | 1 s | 2 s |
| Local speaking ring from the gate | the mic is open in a call | always during a call | whenever the gate is read at 50 or 100 ms, so while the mic is open; measured onset to ring 90 ms median with no meter shown, against 194 ms from the SFU's flag on loopback (e2e `own_ring`) |
| Speaking ring pulse (`UserAvatar`) | the avatar is speaking and the app is resumed | ran while the window was unfocused | frozen on blur |

Platform channel calls to `getInputGate` per second, counted in a session test at the real 50 ms display interval (the Dart side only; a native CPU figure was not taken, see below):

| State | Before | After |
| --- | --- | --- |
| Muted, nothing shown | 1 | 0 |
| Unmuted, nothing shown | 1 | 0.5 |
| Unmuted, Strong on, nothing shown | 1 | 1 |
| Meter shown (muted or not) | 20 | 20 |

Not measured: process CPU of a real call.
The desktop build needs a LiveKit stack and a virtual PipeWire source, and the cost is dominated by the native frame path (rnnoise about 0.7% of a core, dynamics about 0.05%, above), not the poll.
Pushing readings from native instead of polling is not worth a fork change while the poll is at most 20 calls a second only with a meter on screen.

Not changed: the call clocks tick once a second and the video stats sampler already runs only while its panel listens.
Tested on fakes and fake clocks only (`rtc/test/voice_session_level_rate_test.dart`, `app/test/features/voice/mic_resources_test.dart`); a real-hardware check of the OS microphone indicator is still owed.

## When a setting applies

Live means the call keeps its connection, mute and deafen state and published tracks; a track restart reopens only that one track, after a short debounce.
Verified against the code on 2026-10-27.

| Setting | Applies | Notes |
| --- | --- | --- |
| Microphone, speaker device | Live | Web has no speaker picker. |
| Noise suppression (Space default, Standard, Strong, Strongest) | Live | Needs the capture chain (everywhere but macOS). Standard to Strong or Strongest and back reopens the microphone once, because libwebrtc's own filters hand over; Strong to Strongest is a chain flag. The Space default is reread every minute. |
| Input sensitivity, automatic sensitivity, even out loud | Live | Native gate flags, no restart. |
| Push to talk | Live | |
| Per-person voice and screen volume, local mute | Live | Reapplied on every room event; the debug log has a `Volume x...` line per push (applied, failed, or already applied and skipped). |
| Deafen | Live | |
| Watching quality (including Data saver) | Live | |
| Camera device | Live | |
| Camera quality | Track restart | A running camera restarts after 700 ms. |
| Screen share resolution, frame rate, share audio | Track restart | A running share restarts on the same source after 700 ms; if the source cannot be reused the row says "Applies the next time you share." |
| Adaptive stream, dynacast | Next join | Fixed when the room is created; no setting. |
| Echo cancellation, auto gain, codec, bitrate caps | Not a setting | Always on or chosen by the stack. |

Nothing needs a Rejoin button.
Anyone who still reports a volume that does not land can send the in-app debug log, which carries the `Volume x...` lines.
