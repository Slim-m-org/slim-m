<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# Spoken commands end to end (2026-12-21)

The owner suspected the spoken commands did not work in practice.
The 2026-11-22 study fed the model clips and read its text; nothing had driven the whole chain.
This run did: a real server, the real listener with whisper base, a real LiveKit SFU, and speakers publishing synthetic speech into a voice channel, all on one machine.

## Result in short

1. The commands work on the chain as it stood.
   Before any change the server acted on 33 of 45 mark and note commands (73%), and made no false command on 108 ordinary lines.
2. Every miss was the wake phrase or the verb written wrongly.
   The parser now accepts the ones that are safe, and the run's text is replayed by a unit test: 41 of 45.
3. A spoken pause or play pressed the bot's dock control, as the speaker, 4.1 to 4.3 s after the speech ended, and nothing else did (see "Pause and play").
4. From the end of speech to the mark or the bot's press took a median of 4.9 s and a worst case of 8.1 s with three speakers talking at once, on a machine also compiling.
   Most of that is the endpointer's wait and whisper's run; the server adds milliseconds.

## What was run

- LiveKit v1.13.11 in a container with its webhook pointed at the server, since the server learns joins from it.
- The server built from this tree, the listener built with whisper, and `ggml-base.bin` (the model the deployment uses).
- A Space with transcription `always` and voice commands on.
- Python SDK participants, one per voice, each publishing a 48 kHz track in real time: 20 s of room noise, then 23 lines with 1 s of noise before and 7.5 s after each, so the 5 s cooldown never hides a line.
- Nine voices: piper lessac and ryan at length scales 0.85, 1.0 and 1.2, and espeak-ng en-us (150 wpm), en-gb (175) and en-gb-x-rp (130).
- Per speaker, 5 mark and note lines, 6 stream lines and 12 lines of ordinary talk, such as "Can you play that song again later?" and "I will pause for a second and then carry on."
  Two of the command lines say the phrase first and the command in a second utterance 2.2 s later.
- What each line became was read from the transcript and marks routes; the latency is the wall time from the end of the speech to the mark or the press.

## Marks and notes, before the change

| Line | Acted on | What went wrong |
| --- | --- | --- |
| "hey space, mark this" | 7 of 9 | espeak wrote "case pace" and "K space" |
| "hey space, note this, buy milk" | 8 of 9 | "case case" |
| "hey space, clip that" | 9 of 9 | |
| "hey space." then "mark this." | 6 of 9 | "K space.", and "Marcus" for "mark this" |
| "hey space." then "note buy milk." | 7 of 9 | "Nope, buy milk." and "case base." |
| 12 ordinary lines, 9 voices | 0 of 108 fired | |

The two espeak voices are robotic and cost most of the misses; the six piper voices missed twice in 30.

## What changed in the parser

- "hey" may also be written "hi", "k" or "case", only at the start of a line and with a command right after or nothing else said, like the dropped "hey".
  "Say hi, space.", "Press K, space, play." and "In k-space, note that the centre holds" do nothing.
- "Marcus", as the whole command, is "mark this".
- A note drops a leading "this" or "that" only when punctuation follows it: "note this, buy milk" keeps "buy milk", while "note this is important" and "note down payment due Friday" keep every word.
- Not changed, because no safe rule exists: "Nope" for "note", "Mach nis" for "mark this", "case base" for the phrase, and "Renew" for "resume".

Each line the model wrote in this run is in `voice-command-phrase-2026-12-21-fixture.json`, and `commands/tests.rs` replays it: every line that still holds the phrase and a command gives the command, and no ordinary line gives one.
The 2026-11-22 fixture still passes with the wider "hey" at the start of a line.

## Pause and play

54 stream lines in 9 voices: 47 parse now.
The 7 that do not are the same kind of loss: "Renew", "case-case", "case base", and 3 times the second utterance after a lone "hey space." was never written at all (a one-word line such as "Pause." is sometimes dropped by whisper, so the one-breath form is the reliable one).
Whisper also wrote "post-stream." for "pause stream", "playstream." for "play stream" and "player." for "play"; each is accepted only in the shape measured.

Run again with the changed server and a stand-in bot that registers a `pause` control, holds a watch session and toggles when pressed, as the Jellyfin bot does, with one speaker saying the lines in order:

| Line | Stream was | Press |
| --- | --- | --- |
| "hey space, pause stream" | playing | yes, 4.3 s after the speech ended |
| "hey space, play stream" | paused | yes, 4.3 s |
| "hey space, pause the movie" | playing | yes, 4.1 s |
| "hey space, resume" | paused | yes, 4.3 s |
| "hey space, play" | playing | no: already playing |
| "hey space." then "pause." | playing | yes, 4.3 s |
| 12 ordinary lines, including "The stream keeps pausing for me." | | no |

Each press carried the speaker's id and the control's id.
The same run with the ryan voice pressed 4 times, 4.3 to 4.4 s after the speech: whisper wrote "Hey space player." for "play" while the stream was already playing (no press, as it should be), and never wrote the "Pause." that followed a lone "hey space.".
The mark and note lines in both runs were acted on by the changed server as well.

## Not measured

- Real people: accents, microphones, cross-talk and a game running in the background.
- The Windows, Android and iOS clients; nothing here touched a client.
- Whether the owner's own calls write "hey space" any better than the dropped "hey" the 2026-12-17 follow-up found.
