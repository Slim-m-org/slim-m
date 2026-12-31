<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0185 - Studio sends the microphone unprocessed

Status: accepted, 2026-12-31.

## The ask

The owner asked for "a raw studio mode" and agreed to a "Studio" option next to Standard, Strong and Strongest.

## Decision

- Studio turns off echo cancellation, built-in noise suppression, automatic gain, the voice activity gate (and its automatic sensitivity) and "Even out loud sounds".
  Strong and Strongest do not run.
- It is a layer: saved as its own flag (`slimm.voice.studio`), so the person's switches and noise choice are never written.
  An older app reads them as they were.
- Linux and Windows only, the hosts with the desktop capture chain.
  It is a personal choice, never a Space default; no admin rule forces a filter today.
- Push to talk, mute, input volume and input device work as before.
- The microphone is sent at 128 kbps mono, without redundant audio (RED).
  No server or channel limit on audio bitrate exists.

## What still touches the sound

- Opus runs in its "voip" application for one channel, which has a high pass at about 55 Hz: -1.7 dB at 70 Hz, -4.8 at 50, -12 at 30, -19 at 20.
  libopus alone with `-application voip` gives the same figures, and `-application audio` is flat.
  libwebrtc picks it from the channel count, so changing it needs a fork change or stereo, which livekit_client does not send.
- The capture chain still delays by the gate's 20 ms look-ahead; its stages change no sample.
- Full scale is the only clip: a 0 dBFS tone comes back clipped where the codec overshoots.

## Measured

The real `VoiceSession` in a Linux bundle, a private 48 kHz source, a local SFU, and the listener's recording.

| | Standard | Studio |
|---|---|---|
| Speech level, -23 dBFS | +2.2 dB | -0.1 dB |
| Quiet speech level, -55 dBFS | +11.3 dB | -0.1 dB |
| Quiet word starts cut | 3 of 7 | 0 of 7 |
| Tones 100 Hz to 8 kHz | +5 to +6 dB | 0.0 dB |
| 50 Hz / 12 kHz / 15 kHz / 20 kHz | -21 / -13 / -28 / silent | -4.8 / 0.0 / 0.0 / -0.8 dB |
| Full-scale tone, peak | -2.7 dBFS | 0.0 dBFS |
| Sent in the quiet-to-loud test, RED on for both (mean) | 66 kbps | 178 kbps |

## Switching in a call

The filters change at once, with the one capture reopen any filter change makes.
The bitrate does not: `RTCRtpSender.setParameters` through our fork left the encoder at 48 kbps and still answered true.
It is set at publish, so picking Studio during a call says it starts on rejoin, and leaving Studio keeps 128 kbps until then.
Republishing mid-call was rejected because it drops the audio for a moment.
The same holds for redundant audio, which is also fixed at publish.
A switch from Standard during speech left no silent stretch of 30 ms or more in the recording.

## Redundant audio and poor networks

Netem on the sender's uplink only, 30 ms delay, 40 s of speech.

| Sent | 5 % loss: concealed | 200 kbps link |
|---|---|---|
| 48 kbps + RED (Standard), 82 to 87 kbps | 0.1 % | clean |
| 128 kbps + RED, 217 kbps | 0.1 % | 17 % of packets lost, delay grew 1.8 s |
| 128 kbps, no RED, 103 to 107 kbps | 1.5 % | clean |
| 64 kbps + RED, 107 to 110 kbps | 0.1 % | clean |

Studio drops RED, so it does not flood a small uplink.
The price is that loss is heard about as often as it happens.
64 kbps with RED costs the same and hides loss far better; it is the one to take if 128 is not wanted for its own sake.

## Other platforms

Not offered; each would need this.

- macOS and iPhone: Apple's voice processing unit does echo and noise as one and has to be bypassed for the capture, which the fork cannot do today.
- Android: the phone's own canceller and suppressor and the capture source would have to change in the fork, tried on real phones.
- Web: `getUserMedia` constraints turn the browser's filters off, but the worklet chain, the publish options and a measurement in each browser are not done.
