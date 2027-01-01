<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0177 - One noise filter at a time

Status: accepted, 2026-12-30.
Replaces the part of [0103](0103-level-after-suppression.md) that kept libwebrtc's noise suppression running in front of Strong.
The rest of 0103, levelling after the filter, stays as it is.

## The ask

The owner picked "Strong and Strongest stop filtering your voice twice".

## What was found

libwebrtc's suppression ran first and Strong (rnnoise) or Strongest (DeepFilterNet) got what it left over.
0103 kept the two stacked because rnnoise passes some of the steady hiss and hum that libwebrtc removes.
That is true, and it is the smaller effect: what libwebrtc leaves of a chewing or typing sound no longer looks like noise to our filter, and it cuts into the voice.

## Decision

- While Strong or Strongest runs, the microphone opens without libwebrtc's noise suppression, as it already did without its auto gain.
- Standard and Off do not change, and neither does the echo canceller under any choice.
- iPhones and Macs keep their request, because Apple does echo and noise as one unit and libwebrtc answers "no suppression" by dropping both.
- Android keeps its request too, until somebody has tried it on a phone.
  There the phone's built-in suppressor would go off with libwebrtc's, and a phone is often used on loudspeaker, where the echo below counts most.
- When our filter does not run, the capture reopens once with libwebrtc's filters back on.
  Nobody has to notice or do anything; the first call on such a device has about 2 s of unfiltered sound.

Which switch takes effect on which platform is in `docs/voice-input-gate.md`.

## Measured

Two real Linux apps in a call, 46 scenes with 18 steady fans, 14 recordings of a talker with a sound in the same room, and 4 clean voices, each played twice.
Medians, before and after.

| | Strong | Strongest |
|---|---|---|
| Keyboard in a pause, removed | 12 to 42 dB | 33 to 48 dB |
| Chewing in a pause, removed | 2 to 7 dB | 4 to 10 dB |
| Barking in a pause, removed | -1 to 3 dB | 2 to 4 dB |
| Word starts cut off | 23 to 18 % | 27 to 21 % |
| Speech lost in noise | 13 to 12 % | 16 to 14 % |
| Voice quality in noise (ViSQOL, 5 is perfect) | 3.22 to 3.26 | 3.11 to 3.21 |
| Clean voice quality (ViSQOL) | 4.33 to 4.38 | 4.15 to 4.21 |
| Steady fan in a pause, removed | 46 to 47 dB | 45 to 47 dB |
| Steady fan under speech, removed | 9.0 to 7.2 dB | 9.6 to 9.9 dB |
| Words misheard, sound in the same room | 52 to 51 % | 34 to 41 % |

## What gets worse

- A steady fan under Strong is about 2 dB louder while somebody talks.
  In pauses it is gone as before.
- With other sounds in the same room, a speech recogniser misheard 21 more of 289 words under Strongest.
  An earlier run with 46 such recordings showed the same (36.6 to 41.6 %).
- Over loudspeakers, the other side hears a little more of its own voice: 8 to 11-14 % of its talking time under Strong and 4-6 to 6-7 % under Strongest, against 8-9 % under Standard.
  libwebrtc's suppression also removed leftovers of the echo.
  With headphones there is no echo in either case.
- A single mouse click in a pause is removed less under Strong (7 to 4 dB) and more under Strongest (20 to 35 dB).

## Why not the alternatives

- libwebrtc's suppression at its lowest level: it gives back about 2 of 3 dB of steady noise and loses most of what was won on keyboards, and the libwebrtc we ship offers only on and off.
- Its suppression behind our filter: no measurable effect.
- Switching it on only while there is steady noise: the capture has to reopen for that, in the middle of a sentence.

If the extra echo is noticed in real calls, the smallest remedy is to keep libwebrtc's suppression on while the call plays over loudspeakers.
It is not built.

## How it is held

- `rtc/test/native_leveler_test.dart` and `voice_session_capture_test.dart`: what the capture asks for under each choice and platform, one reopen when the choice changes in a call, and libwebrtc's filters back when ours does not run.
- `rtc/test/mic_capture_options_test.dart`: a browser gets the choice also for a microphone picked by name.
