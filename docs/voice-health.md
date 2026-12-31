# Voice health

The client reads `getStats` on every remote voice and on our own published track about every 5 seconds while a call is up.
`AudioGlitchWatch` is the one sampler, and `VoiceHealth` (in `client/packages/rtc`) turns its readings into per-person quality, a log line and a summary.
The targets come from `docs/research/voice-experience-plan.md`, section (b).

## What is tracked

For each remote voice: concealed samples over samples received, concealment events, jitter, mean jitter buffer, packet loss, round trip and audio level.
The mean jitter buffer is the change in `jitterBufferDelay` over the change in `jitterBufferEmittedCount`.
For our own track: packets and bytes sent, the capture level from the media source, and the round trip and loss the far end reports.
Each reading is turned into an interval, the change since the previous reading, so a long clean stretch cannot hide a recent burst.
A muted remote is skipped, because a sender that is not sending would read as concealment.
Silence that was made up for silence is left out of the concealed samples, because a call server that does not send silence causes it on a clean line.
It counts in full when no packet arrived at all, and with 20 ms for every lost packet when more than a quarter was lost, so that a line that was away still shows.
Below a quarter the second copy of each packet repairs nearly all of it, and counting it would mark encrypted calls on a line with 5 % loss.

## Thresholds

`kPoorConcealmentShare` is 5%, the point where concealment is heard as static.
`kRecoveredConcealmentShare` is 3%, the plan's ceiling at 5% loss with 30 ms jitter.
A voice is poor for its gaps alone.
One voice's jitter names nobody: a sender too busy to send evenly makes it on a clean path.
`kPoorJitterBufferMs` (160 ms) and `kRecoveredJitterBufferMs` (120 ms) only pick what the minute line reports and whether gaps count as ours, since a delay still draining breaks up no sound.
`kPoorRttMs` is 400 ms, the ITU-T G.114 planning ceiling, and `kRecoveredRttMs` is 300 ms.
`kPoorSendLossShare` is 5% and `kRecoveredSendLossShare` is 3%, for loss on our own audio as the far end reports it.
`kPoorSustain` is 5 seconds: a stream must stay bad that long before the hint shows.
`kRecoverSustain` is 10 seconds: it must stay clearly good that long before the hint goes.
An interval between the poor and recovered values changes nothing, which is what stops the hint flickering.

## Whose trouble it is

A stream that stays bad says only that we hear gaps.
`judgeCall` in `voice_verdict.dart` names one cause from all streams at once, after each read of the whole call.

| Cause | When | What shows |
| --- | --- | --- |
| `person` | A voice is poor, its latest sample shows 2% loss or a 400 ms ping of its owner, another voice is clean and our own link was not just in trouble | A mark on their tile |
| `connection` | Our round trip or send loss is poor, or several voices are and all of them show loss, or jitter while we send fine (or none delivers a packet) | "Your connection is unstable." |
| `device` | Several voices have gaps with every packet in, our sampling timer runs late, or we send under 85% of our packets for two samples | "This device is too busy for clear sound." |
| `unclear` | Poor, and none of the above | A neutral mark on the poor voices' tiles, no notice |

For 12 s after our own link was last in trouble (`kLinkSettle`: poor round trip or send loss, every voice short at once, or a reconnect) nobody new is blamed or marked.

`connection` and `device` show one notice and mark nobody.
`unclear` shows no notice of its own, and its mark blames nobody: the card says "The sound is breaking up." with that person's ping and loss.
A ping that rounds to 0 ms is left out.

- "Several" is every voice heard, or at least two and at least half of them that turned poor within 10 s of each other (`kBadTogether`).
  Two of six, or two that turned poor far apart, are two people.
- A clean voice is one that is not poor and whose last interval was not bad.
  Somebody who just joined has no interval yet, and a muted person has no reading, so neither counts.
- A call of two is `unclear`, unless our own numbers or our timer say more.
- Late packets alone name nobody and no cause: a stall of the network and of this device look alike.
- "Every packet in" means at least 80% of the expected 20 ms packets arrived, lost plus late under 2%, jitter under 30 ms and a jitter buffer under 160 ms.
  A line that delivers nothing therefore reads as `connection`, not `device`.
- The timer is late when the 5 s sampling timer fires 1 s or more behind, and that is remembered for 15 s.
  It does not explain a voice that lost 2% or more of its packets, nor late packets while another voice is clean.
- A voice keeps the cause it was given until it recovers, so the last one to recover from a shared fault is not marked, and one bad read of a clean voice does not change the words.
  `unclear` is not kept.
  Somebody marked for over 10 s stays marked after a shared fault of ours has come and gone.
- While we send nothing, our round trip is read from the media path, because the far end's report stands still.
- A stream without new numbers for 30 s has no say, and neither has our own once no microphone is sent.
- A reconnect drops the gates and the verdict.

A busy device is inferred, not measured: nothing reads the audio threads themselves.
A server or a shared path that loses or jitters every voice reads as `connection`.
A call that is down sounds one error chime, however often its words change while it tries to come back.

## Where it shows

The notice sits in the call stage, under the header.
It is a status the person did not ask for, so it pushes content down and never overlays it (rule 6 in `docs/design/desktop-vs-mobile.md`), and nothing shows while all is well.
On a canvas it floats above the dock, after the board's own notices.
For `person`, a quiet warning glyph appears in the top-left corner of that tile; for `unclear` the glyph is neutral.
Tapping the glyph opens the connection card, because a hover tooltip never reaches a finger and must not be the only carrier.
The glyph is a per-person marker on that person's tile, so rule 6 does not apply to it.
The tile and the notice both carry a screen reader label.

The log gets one `[voice-health]` line about every 60 seconds, with each person's last minute of concealment, events, jitter, buffer, loss, level and round trip, but only when someone's minute reached a recovered threshold (3% concealment or send loss, a 120 ms buffer or a 300 ms round trip).
A person whose last read gave no audio stats (muted or no report yet) is named with the reason, as `Bob: no audio (muted or no stats yet)`, instead of being left out.
A person whose audio track went missing since the last line is named once as `Bob: no audio (no audio track)`, and is not listed again unless they come back and go missing again.
A minute in which something showed also names the cause, with the numbers behind it:
`cause=device (3 of 3 bad; own rtt=1ms loss=0.0%; timer late=1200ms; Ann loss=0.0% conceal=9.0% late=0 jitter=6ms, ...)`.
A healthy minute goes only to the call diagnostics panel, which shows the latest one, so a long clean call no longer fills the 200-entry debug log and pushes out what went wrong.
A transport reconnect is two lines: one when it starts and one when it ends, which carries its retry count and any escalation.
When the call ends it gets a summary: p50 and p95 of concealment, jitter buffer, jitter, round trip and loss, for everyone pooled and for each person.
A last line counts the transport blips, the times LiveKit's own resume or restart ran, with their total and longest duration; it is absent when the transport held.
Sampling pauses and the ping readout clears while one runs.

The jitter buffer's other work is logged when the platform reports it: late packets discarded, playout sped up (accel) or slowed down (decel), and concealed samples that were silence.
The summary pools them for everyone, with zeros shown, and lists a person only when theirs is above zero.
The minute line does the same per person.
A person's screen-share audio is sampled every fourth read under its own `Name (share)` entry and never flags a poor connection.
Our own line adds `erl` and `erle`, the echo canceller's return loss and its enhancement in dB, only when the platform reports them.
The first call also logs the raw media-source stats entry at debug level, to show which of those fields a platform has.
There is no "use headphones" hint: echo return loss reads near zero with headphones and is capped low, so no threshold on it would be right.

Settings, Troubleshooting, "Last call audio" shows the pooled summary of the last call that ended in this session.
It is kept in memory only, so it is empty after a restart; the log line is the durable record.

## After a network loss

LiveKit repairs a call with a resume, and with a full restart once that failed.
Each attempt dials the signalling socket for up to 10 s, with a pause of up to 8 s before the next.
Five things of ours keep that from costing silence once the network is back:

- `SignalRoute` ends a dial that LiveKit gave up.
  LiveKit only stops waiting for it, so it used to land up to 14 s later and ask the server to resume a call that had been restarted since, which tore the restarted call down.
  Hanging up ends the dial too.
- `TcpRace` starts a new TCP connect every 1.5 s beside the ones still waiting, because TCP itself waits 1, 2, 4, 8 and 16 s between its tries.
  A refused connect is an answer and ends the dial.
- `ReachReturn` ends LiveKit's pause as soon as a host that was gone answers again.
- `CallEngine.resumeConnection` ends once the server sends the resume away, as a restarted LiveKit does; LiveKit's client ignores that for 10 s.
- `RoutedSignalClient` ends LiveKit's own check early.
  After a failed restart LiveKit asks the server for the reason, over a connect without any limit, and TCP's pauses held the repair for seconds after a longer loss.

Before every resume and restart `CallEngine` also asks our server whether the call is still this device's, and dials nothing without a yes.
While the media still flows, a server that is away is asked again for as long as that lasts, so a restart of our server ends no call and spends none of LiveKit's ten attempts.

The browser gives a page no way to end a socket it is still opening, so the web app has the first of these only in part, and `TcpRace`, `ReachReturn` and the shorter check not at all.

## Uplink test

An admin can measure what the server host can send, from Calls in Space settings, folded under "Video and connection".
`POST /space/uplink-test` uploads about 40 MB of zeros to `SLIMM_UPLINK_TEST_URL`, which defaults to `https://speed.cloudflare.com/__up`.
The upload stops after 20 seconds, and a slow link is then rated on the bytes the sender had taken by that point.
It needs MANAGE_SERVER, is recorded in the audit log as `space.uplink_test`, and sits behind the write rate limit.
It is refused with 409 while any voice session is open, because the upload would hurt the call, and with 429 within a minute of the last result.
A second test while one runs is refused with 409.
The last 10 results are kept in `uplink_tests`, and `GET /space/uplink-test` returns them newest first.
The row shows the last result as "<n> Mbit/s, <date>", and under it a suggested screen share quality and how many viewers each tier can serve.
Only 70% of the measured rate counts as usable, which leaves room for call audio and overhead.
The server sends one copy of a share to every viewer, so a share watched by 4 people costs 4 times its bitrate, and the counts cover every viewer of every share.
The suggested quality is the tallest resolution at 30 fps that serves 4 viewers at once, never below 720p.
Bitrates come from `ScreenShareQuality.bitrateTable`, and simulcast layers are not counted.
The suggestion is advice only; the ceiling itself is still set under Screen share quality.

## The connection card

The mark on a tile opens a card with that person's ping and the share of their audio lost over the last 15 seconds.
It takes the same verdict: if that turns to `connection` or `device` while the card is open, it shows that sentence and our own numbers.

LiveKit reports nobody else's round trip, so each app sends its own to the call as a lossy data message on the topic `slimm.ping`.
It is sent at most every 10 seconds, after a change of 20 ms or a fifth, and repeated after 20 seconds unchanged.
A reader takes 0 to 10,000 ms, and drops a value after 30 seconds of silence.
It needs the data grant a token already carries with the canvas permission, so a member without it shows no ping.
In an encrypted call it is sent the same way and is not sealed: the call server can measure the same number itself.
