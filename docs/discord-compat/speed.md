# How fast a Discord server can be copied

The limit is Discord's, not ours.
What follows is what the limits allow, what was measured on a real test server, and what this server managed against a made-up Discord that enforces the same limits.

## What Discord allows

| Limit | Value | Where it is from |
| --- | --- | --- |
| Messages in one page | 100 | Discord's documentation |
| Requests of one bot, all together | 50 a second | Discord's documentation |
| Pages of one channel | 5 at once, one more each second | Measured: 15 pages of one channel took 15.8 s without a refusal |
| Channels among each other | separate | Measured: 8 channels at once gave 131 pages in 19 s without a refusal |
| Counting by search | 6 at once, one more every 0.83 s, for the whole server | Measured from its headers |
| Pins in one page | 50 | Discord's documentation |

From these follows, whatever the program does:

- **One channel gives about 100 messages a second**, 360,000 an hour, 1.44 million in four hours.
- **A whole server gives at most 5,000 messages a second**, so 5 million need at least 50,000 requests and 17 minutes. That takes 50 channels of equal size that are read at the same time.
- **The largest channel decides.** 5 million messages in under four hours are possible only if no single channel holds more than about 1.4 million. A channel with 3 million takes more than eight hours, however small the rest is.
- **Every thread costs at least one request**, so 100,000 threads take at least 34 minutes. A thread with pins costs one more.
- Files come from another host with limits of its own, which are not documented. The copy finds out how many at once are allowed.

There are ways around these limits, such as several bots or the token of a person.
They break Discord's terms and are not used.

## Measured on a real server

A test server with invented content: 18 channels and threads, 2,050 messages, 91 files.

| What | Result |
| --- | --- |
| A full page of 100 messages | 371 ms in the median, 1.2 s at worst, 88 KB, 20 pages |
| A page of a nearly empty channel | 160 ms in the median |
| A file | 193 ms in the median with 8 at once, 6.3 MB in 91 files in 3.1 s |
| Times over a limit | 0 |
| Delay until search counts a new message, a deleted one | 41 s, 61 s, one try each |

A page takes less than the second its channel has to wait for the next one, so the answer time costs nothing.
Reading this server and playing the recording to the importer gave 2,049 messages in the same order and with the same times, and one line that only points at another message.

## Measured with the made-up server

`scripts/discord-compat/import_speed.py` starts the real server program, copies from `slimm-fake-discord`, and has somebody send an ordinary message twice a second.
All of it ran on a desktop PC that was busy with other builds (load of 15 to 50 on 32 threads), with the server at low priority and 6 GB of memory for both programs.
The numbers are from made-up data.

### Runs that finished

| Messages | Threads and posts | Discord's limits | Files and pictures | Time | Messages a second | A message sent meanwhile: median, p95, worst | Most memory |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 111,285 | 1,369 | off | without | 151 s | 739 | 19, 81, 339 ms | 102 MB |
| 33,551 | 410 | off | with | 82 s | 411 | 4, 30, 53 ms | 86 MB |
| 33,551, killed 11 times | 410 | off | with | 75 s | 449 | 10, 48, 212 ms | 92 MB |
| about 33,600 | 410 | as measured | with | 116 s | 290 | p95 96 ms, worst 489 ms | not noted |
| 334,568, killed 5 times | 4,102 | as measured | with | 2,118 s | 158 | 9, 491, 4,209 ms | 135 MB |
| the same server again, after 15,000 changes | 4,102 | as measured | with | 1,126 s | compared, not copied | 8, 332, 9,975 ms | 135 MB |
| the same server into an empty Space | 4,102 | as measured | with | 1,493 s | 224 | nobody wrote | 140 MB |

- Killing the server with `SIGKILL` every six seconds cost nothing but the messages people sent in that moment: 6 of 150 failed. It was back after 0.1 to 0.5 s.
  The two copies of the same server, one killed and one not, were compared message by message: 431 channels, no difference.
- No message was out of order in any run, every one was found by the search, and SQLite's own check was clean.
- **Files were the slowest step where there are many**, see the next section.
- The first row was measured with an earlier build, before several of the changes that make a page cheaper to write.

### Many files

The copy begins with eight files at once and stores up to 32 in one step.
After every 32 files that came through there is one more at once, up to 16.
At the first refusal, timeout or broken transfer it is half as many, and after a refusal nothing is asked for until the time is over that Discord names.
A refusal does not count as a try of the file; after 20 refusals without a single file between them the copy pauses, but not before all messages are read.
Every file is on disk before its row says so, but the names of one step share one wait for the disk.
Before, each file waited for the disk by itself while no other could be stored.
Messages never wait for files; at most 64 fetched files wait for their step, on disk and closed.

Measured on a home server, the same 36,854 messages with the same files, without Discord's limits:

| | One at a time | In steps |
| --- | --- | --- |
| Whole copy | 132 s | 34 s |
| Of it after the last message, nearly all files | 93 s | 13 s |
| A message sent meanwhile: p95, worst | 26, 268 ms | 22, 100 ms |
| Load of the machine | 11 to 12 | 8 |

Part of the difference may come from the lower load.
These runs were made with eight at once all the time.
From Discord itself a file takes about 0.2 s, so eight at once give 30 to 40 a second, 16 perhaps twice that, and storing is not the brake any more.
Eight at once went well with the real Discord; more was only tried with the made-up one, which refused above three.

### The copy of 300,000 messages

The three last rows of the table are one run, made for correctness on a computer that was very busy (load of 30 to 60).
The server was killed at five random moments of the first copy.
Then 5,860 messages were deleted on the made-up Discord, 4,546 edited and 1,335 written, 3,321 got other reactions, and one page came back empty for no reason.

| Compared with Discord, field by field | Copy that was killed and repeated | New copy |
| --- | --- | --- |
| Messages | 329,680 | 329,680 |
| Missing, doubled | 0, 0 | 0, 0 |
| Channels in another order | 0 | 0 |
| Messages with a field that differs | 0 | 0 |

- `scripts/discord-compat/against_discord.py` compares, and shares no code with the importer.
- The two copies differ from each other in what one of them saw before it was deleted: 559 replies still name an original that is gone, which a new copy cannot know. 219 messages kept old details of super reactions beside them; that was a fault and is fixed.
- The database has 417 MB, about 1.2 KB a message, with the search index.
- Reading took 1,036 s, because the largest channel has 83,000 messages and gives 100 a second. The files took most of the 880 s after that; it was made before they were stored in steps.
- 7 messages people sent failed in the first copy, which includes the kills. 2 failed in the second without a kill: SQLite's `PRAGMA optimize` held the database for 30 s on the overloaded disk.

### The copy of 5 million messages

On 2026-12-23, at Discord's limits, without files and pictures: 5.59 million messages of 50,000 people in 68,377 channels and threads.
**It is two parts and not one clean number**: the computer restarted during the run, and the copy went on from its last page.
Other work ran beside it from 17:10 on, and from 18:03 to 18:25 a test of something else pushed the load above 600.

| | First part, 16:02 to 19:28 | Second part, 19:32 to 20:30 |
| --- | --- | --- |
| Working time | 12,353 s | 3,426 s |
| Structure and people | about 10 minutes | about 10 minutes, read again after the restart |
| Messages | about 196 minutes | about 37 minutes |
| Final look at everything that changed meanwhile | | about 9 minutes |
| Messages copied | 5,364,335 | 219,276 |

The steps are read from a line written once a minute, so each may be a minute off.

Together that is 15,779 s or 4 hours and 23 minutes of work, and 4.5 minutes in between when nothing ran.
The aim of 4 hours was missed.

- **The largest channel decides, and that is Discord's limit.** Its 1.39 million messages came at 98 to 100 a second, which is all Discord gives for one channel, so it alone takes 3 hours and 51 minutes at best.
  The heavy load did not slow that down: 98 a second in that window.
- **Everything but the largest channel was read after about 6,600 s, 1 hour and 50 minutes**, structure and people included. A server without such a channel sees that.
- Reading began at 2,500 messages a second and fell as channels came to their end: 670 after 47 minutes, 200 after 95 minutes.

`against_discord.py` compared the whole copy with the made-up server, across the break:

| | |
| --- | --- |
| Messages compared | 5,583,611 |
| Missing | 0 |
| Doubled | 0 |
| Out of order | 0 |
| Channels in another order | 0 |
| Fields that differ | only files (stickers), which were left out |
| Threads not copied | 7, with 127 messages |

The seven are private threads under an announcement channel.
Discord has none there, so the importer does not ask for them, and the made-up server makes some by mistake.
The report names the gap: 40,225 messages counted and 40,098 copied.
Another 5,927 lines on Discord only point at the first message of a thread and are not copied as messages.
Every message is in the search, and SQLite's own check was clean before the second part and after it.

Somebody wrote a message twice a second all the while:

| | Messages sent | Gaps of over a second | Longest gap |
| --- | --- | --- | --- |
| 16:02 to 17:10, nothing else running | 8,162 | 0 | 0.7 s |
| 17:10 to 18:03 | 6,192 | 40 | 7.2 s |
| 18:03 to 18:25, disturbed | 2,410 | 76 | 4.5 s |
| 18:25 to 19:28 | 7,440 | 33 | 5.1 s |
| Second part | 6,838 | 8 | 1.6 s |

- A gap is the time from one message to the next. It is half a second when the answer came in time, and longer when it was slow or failed.
- The second part was measured directly: half of the answers took under 3.6 ms, 95 of 100 under 19 ms, the slowest 1.6 s, and none failed.
- For the first part these measurements were lost in the restart. The gaps come from the messages themselves, and **how many failed is not known**; the server's log has no error.
- Waiting for the one place to write took 0.1 ms in 95 of 100 cases of the second part, and 1.6 s at worst.
- `PRAGMA optimize` never took over a second, in either part. How long each checkpoint took was not measured; the write-ahead log grew to 72 MB at most.
- 167 statements took over a second, 14 of them before 17:10 and 69 in the disturbed 22 minutes. No question about the progress went unanswered.
- The server used 671 MB at most in the second part, far more than in the smaller runs. For the first part only the whole group is known, with the made-up Discord and the file cache: 4.6 GB.
- The database has 6.5 GB, about 1.2 KB a message.

### Runs that did not finish

- **5 million messages, 68,377 channels and threads, limits four times as fast, without files**, three tries before the run above:
  1. Stopped after three minutes. All channels were made in one transaction, which kept the database for longer than the five seconds others wait. They are made fifty at a time now, and an error of that kind no longer stops the copy.
  2. 1.8 million in 28 minutes, then ended by hand. It began with 1,580 messages a second and had fallen to 546, because each page needed hundreds of small statements and each thread two or three transactions of its own. The database had 2.2 GB by then.
  3. With one statement per table and page. It was ended after a minute, so there is no number for the change at that speed.

### What 5 million would take

This is worked out, not measured, except where the run above is named.

- At the 546 messages a second of the second try, 5 million take 2.5 hours. It was still getting slower then, so this is no promise; at the 1,500 it began with they would take under an hour.
- The made-up server has 1.4 million messages in its largest channel. At Discord's limits that channel alone takes 3.9 hours. Structure and people come before it and the final look after it, 10 minutes each in the run above, so four hours are not possible there.
- Files come on top and depend on how many there are. At 30 to 40 a second, which eight at once give, a million files take seven to nine hours, side by side with the text.
- Memory grows with the number of channels and threads: up to 140 MB with 4,102 threads, 671 MB with 68,377.

## Running the copy again

Discord tells nobody afterwards that an old message was edited, and one more and one less look like nothing in a count.
So a later copy reads every channel again, whole, and compares each message.

- That takes as long as reading it the first time: about 100 messages a second per channel, and 5,000 a second for the server.
  Files and people are not fetched again, unless they changed.
- It writes down after every page how far it is, so a restart costs one page of each channel that is being read, about a second, and not the hours a channel of a million messages takes.
  The lists of channels, threads and people are read again first, which took 10 minutes for the 68,377 of the large run.
  Where counts differ after a first copy, the search for the place starts anew: at most 200 counts, one a second, for a channel with its threads.
- With `quick` it takes one count per channel and the newest 1,000 messages of each. It finds what was written since, and deletions that change a count, but no edit of an older message.

## Decisions that came from measuring

- **The search index is filled along the way.** Filling it afterwards is faster (5,201 messages a second against 3,398 in pages of a thousand, on 600,000 made-up rows), but both are far above the 100 a second of a channel, and search stays right during the copy.
- **One page is one transaction.** Larger ones are a little faster and hold everybody else up: with 5,000 rows the longest took 9.4 s.
- **Only one page waits for the database at a time**, so a message somebody sends stands behind one page at most.
- **Comparing by counting** costs one request for a channel with all its threads. Asking for each thread would take 0.83 s each, more than reading it.

## What was not measured

- A real server with millions of messages, or with more than 100 channels.
- Whether Discord answers the old pages of a very long channel slower than the new ones.
- A server where search is switched off or still being built. There every channel is read twice, which doubles the time.
- Whether the count of the search is exact in channels with millions of messages. If it is not, the copy reads the stretches again that seem to differ, and says so in the report.
