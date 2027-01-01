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
- The microphone is sent at 192 kbps in Opus's music mode, one microphone in both channels, with redundant audio (RED) as in Standard.
  No server or channel limit on audio bitrate exists.
- A link that cannot carry it gets 64 kbps in the same mode until it recovers.

## How the encoder is told

libwebrtc runs Opus as "audio" only for a stereo stream, and takes that from `stereo=1` in the answer's Opus parameters (`audio_encoder_opus.cc`, `SdpToConfig`).
Our own peer connection writes it into the server's answer, with `b=TIAS` for the rate; the track is published with room up to 192 kbps.
Standard gets its 48 kbps the same way on Linux and Windows, and other platforms are untouched.
`RTCRtpSender.setParameters` cannot do this: the fork changes copies of the encodings and never calls `set_encodings`, so nothing moves and it still answers true.
This holds for video as well, and is not fixed here because shares would start to behave differently.

## What still touches the sound

- Opus itself. The error lies 30 dB (speech) to 34 dB (instruments) under the sound.
- 20 kHz is 8.5 dB down at 192 kbps; 18 kHz and below are flat within 0.1 dB.
- The capture is one channel. The report of one channel in the fork is only a label; the real limits are libwebrtc's audio processing, which mixes down for any active step or for our gate, and the gate itself.
  Real stereo needs both opened for two channels, the server's stereo mark on the track, and listeners that ask for stereo. Not tried.
- The capture chain still delays by the gate's 20 ms look-ahead; its stages change no sample.
- Full scale is the only clip.

## At the listener

- Our apps ask for one channel, so the two equal ones become one without loss.
- One voice alone passes libwebrtc's mixer untouched; with two or more at once a limiter runs over the sum (`frame_combiner.cc`).
- A changed personal volume scales the sound; in a browser peaks above 0.8 of full scale are rounded off by our volume limiter.
- Phones play a call through the system's call path, which may add its own shaping. Not measured.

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

That table is the first version: 128 kbps in the "voip" mode without RED. Its bass loss (-4.8 dB at 50 Hz, -19 at 20) is gone.

### Rates in the music mode, with RED

Same call, one microphone, speech and eight CC0 instrument notes (VSCO 2 CE). One run each.

| Rate | Sent, with RED | Error, speech / instruments | ViSQOL audio, speech / instruments |
|---|---|---|---|
| 48 (Standard, all filters) | 87 kbps | not comparable | 3.68 / 4.04 |
| 128 | 185 kbps | -27.2 / -29.2 dB | 4.518 / 4.691 |
| 192 | 268 kbps | -30.4 / -34.1 dB | 4.530 / 4.699 |
| 256 | 191 kbps | -32.7 / -38.5 dB | 4.531 / 4.704 |
| 320 | 227 kbps | 60 packets lost, no fair figure | |
| 510 | silence | the packets are too large and nothing arrives | |

"Sent" is the payload the listener received.
At 256 the second copy no longer fits a packet and libwebrtc leaves it out, which is why less is sent.
192 is the highest rate that keeps the copy, and nothing above it gained anything ViSQOL sees.

## Switching in a call

Studio takes effect at once: the last offer and answer are set once more on our side, with the new parameters, and the server is not asked.
A real call went Standard, Studio, Standard during speech: no silent stretch of 30 ms or more on the way in, one of 50 ms on the way out, and nobody dropped.
A muted microphone changes with the unmute, because a new encoder starts the recording.

## Weak links

Opus's own error correction does not work in the music mode, so RED protects.
Netem on the sender's uplink, 30 ms delay, 40 s of speech, one run each.

| Link | Result |
|---|---|
| 5 % loss | 0.1 % concealed at the full rate |
| 400 kbps | full rate, 0.2 % concealed, some damage in the first 4 s |
| 200 kbps | falls to 64 kbps after about 12 s; until then it floods: 6.6 % concealed over the run and the delay grew by about a second |

The lower rate starts when more than 10 % is lost or the round trip is 250 ms above its best, read every 5 s.
The full rate is tried again after 30 s, then after two minutes, and then no more in that call, because each try floods a small link.

## Other platforms

Not offered; each would need this.

- macOS and iPhone: Apple's voice processing unit does echo and noise as one and has to be bypassed for the capture, which the fork cannot do today.
- Android: the phone's own canceller and suppressor and the capture source would have to change in the fork, tried on real phones.
- Web: `getUserMedia` constraints turn the browser's filters off, but the worklet chain, the publish options and a measurement in each browser are not done.
