<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# Spoken kick and timeout: how names are heard (2026-12-21)

The spoken kick and timeout only offer a list; a person still chooses and presses (docs/decisions/0113-call-transcripts.md).
That design assumed names would be written badly and never measured it.
This run did, on the same chain as `voice-command-end-to-end-2026-12-21.md`: real server, real listener with whisper base, real LiveKit, synthetic speech published into a voice channel, all on one machine with the SFU's STUN server pointed at loopback.

## Result in short

1. Whisper base writes the verb and the phrase well enough: 148 of 176 spoken kicks and timeouts (84%) became an order with the right act, and the length of a timeout was right 89 times in 92 (97%).
2. It does not write names well.
   The right person was in the list for 76 of 176 lines (43%), or 76 of the 148 parsed (51%).
   Whenever the right person was in the list they were first, and the list was the same when all 41 names were on the call.
3. No line without the phrase gave an order (40 of 40), and no ordinary line that began with the phrase did either (16 of 16).
4. The name is the weak point, not the grammar.
   The list is therefore never skipped: with a hit rate near half, one press on a single match would act on the wrong person often enough to matter.

## What was run

- The server, listener, whisper base model and Python SDK publisher from the earlier run, with their own ports and container, and no contact outside the machine.
- A Space with transcription `always`; the server only wrote the transcript, since the order parsing here is replayed from the text.
- Four voices: piper lessac at length scale 1.0 and 0.85, piper ryan at 1.0, and espeak-ng en-us at 150 wpm.
- 41 varied names, said once per voice by line: short ones (Al, Bo, Ty), common ones, ones whisper has to guess (Siobhan, Aoife, Nguyen, Zoltan, Dmitri), two-word names (Big Dave, Jean Luc, Mary Ann, Sam Smith, Pixel Fox) and one long one (Bartholomew).
- Both verbs and several lengths: "kick NAME", "kick NAME out", "kick NAME from the call", "timeout NAME", "time out NAME for five minutes", "for ten minutes", "for twenty minutes", "for half an hour" and "for an hour".
  Three more names were said as "Hey space." then "Kick NAME." or "Timeout NAME." in a second utterance.
  Alex, Priya and Dmitri were therefore said 8 times and every other name 4 times: 44 lines a voice, 176 in all.
- 14 lines that must not count, with 10 of them without the phrase ("Can you kick the ball over here?", "Everyone take a time out for lunch.", "Kick Alex.", "Timeout Alex for five minutes.") and 4 after it ("Hey space, kick off the meeting.", "Hey space, time out for lunch.", "Hey space, we should kick off at noon.", "Hey space, I need a time out.").

Each line the model wrote is in `voice-command-names-2026-12-21-fixture.json`, and `call_audio/commands/moderation/measured.rs` replays it.
The test holds every number below as a floor, so a change to the grammar or the matcher that makes it worse fails.

## Reading the lines

The "right person listed" figures put the person in a small call, themselves and the five names after them in the pool, and also in a call with all 41 names, matching the heard name with `names::match_people` against each person's display name and username.

| Measure | Lines | Share |
| --- | --- | --- |
| Spoken kicks and timeouts | 176 | |
| Read as an order | 148 | 84% of 176 |
| Right act | 148 | 100% of 148 |
| Right length, of the 92 timeouts | 89 | 97% |
| Right person in the list, small call | 76 | 43% of 176, 51% of 148 |
| Right person first, small call | 76 | 100% of those listed |
| Right person in the list, all 41 on the call | 76 | the same 76 |
| Ordinary lines without the phrase that gave an order | 0 of 40 | |
| Ordinary lines with the phrase that gave an order | 0 of 16 | |

By voice, the right person was listed in 25 of 44 lines (lessac 0.85), 22 (ryan), 19 (lessac 1.0) and 10 (espeak).
The three piper voices together: 66 of 132, 50%.
The robotic voice is worse mostly because of the name: it was read as an order 34 times in 44 and listed 10.

## Where the 28 unparsed lines went

- 13 lines where the verb was written as something else: "Kit Kellex", "good colleagues", "cook me a", "get Lucy", "time belt", "Tine out", "tie now of", "Tynout", "Kee-Kee-Doh".
- 8 lines where the verb was joined to what followed or inflected: "kicks then", "kickator", "kicking grid out", "kicking without", "KickSman".
- 3 lines where "kick Al." became "kick out." and nothing was left to be a name.
- 3 lines where the phrase was not written: "He's peace", "High space" and "Heyspace".
- 1 line where the name was dropped: "time out for 20 minutes" for "time out Ada for twenty minutes".

## Names

Said but never in the list, in any voice: Aida, Aoife, Big Dave, Bo, Jean Luc, Mateusz, Mia, Nguyen, Siobhan, Ty, Zoltan, Al and Sven (Al and Sven were never read as an order at all).
Found in at least 3 of 4 voices: Priya, Ryan, Nick, Mary Ann, Pixel Fox, Dragon Slayer, Alex, Bartholomew, Brian, Chloe, Hiroshi, Jose, Marcus, Olga and Rajesh.

What whisper wrote instead is mostly a different word, not a near spelling, which is why edit distance does not help:

| Said | Written |
| --- | --- |
| Priya | "pre", "pre eyes" |
| Xavier | "savior" |
| Dmitri | "to me tree", "the meat tree", "demetri" |
| Zoltan | "sultan", "to the old town" |
| Ty | "time", "tie", "tight" |
| Mia | "me" |
| Bo | "bow", "go" |
| Tobias | "to buy us" |
| Big Dave | "big day", "big vein" |
| Jean Luc | "jean luke", "the loot" |
| Siobhan | "chivon", "should run", "you ve all been" |

Two edits is the matcher's limit for names of 8 letters or more and one edit below that, so "jean luke" (two edits from "jeanluc") and "big day" (two from "bigdave") are out of reach by design.
Marcus and Katherine once each came out as "to marcus" and "to catherine", with an extra word at the front.

## The ordinary lines

None of the 40 without the phrase gave an order, including "Kick Alex." and "Timeout Alex for five minutes.", which whisper wrote as "Kick out, Lucas." and "Time out analytics for 5 minutes.".
None of the 16 with the phrase did either.
"Kick off the meeting", "time out for lunch" and a leading "for" with no name are refused by the grammar itself; "we should kick off" and "I need a time out" never have the verb right after the phrase.
Whisper also wrote "cook half the meeting" and "Space in tight, so kick pre-off the shared drive", which no rule reads as an order.

## What this means for the design

- Keep the list and the two presses.
  A name heard right is listed first every time, but whisper gets it right about half the time, so a single press on one match would pick the wrong person or nobody about as often as the right one.
- A hit rate of one in two is a fine offer and a poor command.
  The person speaking sees the list within a few seconds and can open a profile when it is empty, which is what the copy for "nobody matched" says.
- The cheapest improvements would be on the listener's side, not the matcher's, and were not measured: giving whisper the names of the people on the call as a prompt, and a sound-alike tier in the matcher.
  Neither is part of this change.

## Not measured

- Real people: accents, microphones, cross-talk, a game running in the background.
- Latency: the earlier run's 4.9 s median from the end of speech holds, since the chain is the same.
- Names written in other scripts, and names that are ordinary words ("Will", "Grace").
- The clients; nothing here touched one.
