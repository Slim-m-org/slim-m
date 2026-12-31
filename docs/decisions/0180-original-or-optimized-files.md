<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0180 - Original or compressed files, when a server is copied and later

Status: pictures and videos are built, 2026-12-30.
Videos need the optional video transcoder beside a self-hosted server; [hosted Spaces](#hosted-spaces-designed-not-built) have none yet.
What was shown is a list of its own, for [pictures](#what-was-shown-for-pictures) and for [videos](#what-was-shown-for-videos).

## The ask

Whoever copies a Discord server or a Slack workspace chooses between ORIGINAL, every file as it was sent, and COMPRESSED, smaller files that look the same.
An administrator can also shrink the files of a whole Space later, by hand, when storage has grown large.
That starts with a check that changes nothing.

Files are stored by their content, so exact duplicates cost nothing already.
Looking for near duplicates is left out: it saves little, and a mistake silently shows somebody a different picture.

## The shape in one paragraph

One function shrinks one picture, and it is the one uploads already use (`media/compress`).
A copy calls it between fetching a file and storing it; the later pass calls it for each stored file.
The smaller file takes the place of the original under the same attachment id, so nothing that names a file has to change.
Pictures need no new program and no new library.
Videos are [the second step of the same pass](#videos), done by a program of its own.

## A file keeps its id

An attachment's id is the sha256 of what was sent, and a dozen tables, old links, bots and offline apps hold it.
Giving a smaller file a new id would mean rewriting all of them in one step, and every link outside would need a list of old ids.
So the id stays, and a smaller file is stored beside it as `<id>.small`, the way a kept original already is as `<id>.orig`.
The original then goes.

Migration 0490 adds:

- `attachments.full_size`: the size before it was made smaller, 0 for a file as it was sent.
  A value above 0 means `<id>.small` is the file.
  `size` and `content_type` always describe the stored file, so every total and every download header stays right.
- `attachments.small_sha256`: the digest of the smaller file.
  Its name says nothing of its bytes, and the backup and the drill have to notice a damaged copy.
- `attachments.looked_at`: the newest step that looked at this file, 1 for pictures, 2 for videos.
  Uploads that were compressed on arrival get it too, so nothing is shrunk twice, and a later step still finds what an earlier one left alone.
- `attachments.is_copied`: a copy of another server brought this file.
- `make_smaller`: one row for the later pass, with its state, scope, step, how far it is and the bytes before and after.
  Who started it stands in the audit log.
  Its `turn` goes up with every check and every start, and a start names the one it saw, so nobody begins with what somebody else checked meanwhile.
- `smaller_tries`: the pictures that were being worked on when the server stopped.
  One that was there at two stops is left as it is until the next check.
- `make_smaller.kinds` and `only_new` (migration 0491): whether the pass is about pictures, videos or both, and whether it began by itself after a copy.
- `.small` as a third allowed suffix in `sealed_blobs` and `lost_sealed_blobs`, whose checks allow two today, so both tables are made anew.

What follows from it:

- Every function that opens an attachment takes the mark from the row together with the id, so a reader cannot forget it.
  One that finds the file or its length changed under it reads the row once more.
- A download link's validator gets the mark too, so a broken-off download never joins two different files.
- The posted name stays in the database, because a second copy compares names with Discord.
  Only when a file is saved does its ending follow its type, in the download header and in the app.
- The same bytes sent again are the same file and get the smaller one.
- The export names files by id, so its index marks those whose bytes are smaller and do not hash to their name.
- The backup, the restore and the drill learn the suffix in the same release.
  From reading them, an older script reports such files and does not pass over them silently.
- The row is held against the files on disk before anything is removed, and when a file is missing or has another length.
  A database that is older or newer than its files, as after a restore, is put right by whichever of the two forms is there.

## What COMPRESSED does with pictures

A file is replaced only by one that is at least 10% smaller.
The longest side is at most 4096 px, but the short side stays at least 2160 px where the picture has that, so a long screenshot of a chat or a panorama stays readable.
A JPEG never gets less colour resolution than it had.
Whatever fails, does not fit into memory or is not listed here stays exactly as it is.

| Kind | What happens | Size left, measured |
| --- | --- | --- |
| JPEG photo | JPEG at quality 90, within the size above | 55% for untouched phone photos; photos already squeezed gain nothing and stay |
| PNG screenshot, drawing, sticker, transparency | same pixels, packed better | 67 to 86% |
| PNG that is a photo or a game picture | JPEG at quality 90 with full colour resolution | 20 to 22% with halved colour resolution, a little more with full |
| PNG with its own colour description, or with text when photo metadata is kept | same pixels, packed better, colours described as before | not measured |
| PNG with something behind its end, when photo metadata is kept | stays | - |
| BMP, TIFF | PNG or JPEG by the same rules | not measured |
| WebP photo | JPEG only when larger than the size above | 100% otherwise, so it stays |
| HEIC | stays, because it grew to 124% | - |
| AVIF, gif and anything that moves | stays | - |
| Sound, documents, archives | stays | - |
| Video | see [Videos](#videos) | - |

Emoji, profile pictures and banners that a copy brings take a path of their own and stay out.
Measured on 142 free or generated pictures at 256 MB and 2 CPUs, a photo took 0.26 to 0.43 s and the slowest screenshot 1.4 s.
All of them together went from 326 to 257 MB, but that mix is ours and says nothing about anybody's Space.

Three repairs in the shared code come first:

- A JPEG made from a JPEG has to save the 10% that the research note promises.
  Today a single byte is enough, and pictures lose quality for nothing.
  This repairs ordinary uploads too.
- For copies and the later pass, "always convert" does not apply, so no HEIC grows.
  Uploads go on converting it, because no app draws it.
- Pictures from a PNG keep full colour resolution.
  With halved colour, game pictures scored 61 to 79 where photos scored 82 to 88, and thin green text got duller.
  If they stay under 80 or a difference is visible, PNG game pictures are only packed and never become JPEG.
- Smooth pictures made from a lossless one get quality 97.
  At 90 a dark sky or gradient was off by 1.3 levels in the worst patch, which shows as steps; at 97 it is 0.5.
  They cost next to nothing: 57 KB of 1.56 MB instead of 16.

One picture is worked on at a time.
In a 256 MB Space a 12 megapixel PNG and a 12 megapixel progressive JPEG do not fit the memory budget and stay; they are not marked as looked at, so a larger server can still take them.
A shrunk picture follows the Space's photo metadata setting; one that stays keeps what it carries.
Even with "keep all", a TIFF that becomes a JPEG loses its own tags, and a WebP that becomes one loses its XMP block.

## The choice when a server is copied

ORIGINAL is the default in both places: its files can still be made smaller later, while COMPRESSED cannot be taken back.

In the app, a row under "Files", shown while that is on:

| | Words |
| --- | --- |
| Label | File quality |
| Choices | Original, Compressed |
| Hint for Original | Every file stays exactly as it was sent. |
| Hint for Compressed | Compresses images, not videos. Original images are not kept. |
| The same with a video transcoder | Images are compressed during the import, videos afterward. Originals are discarded. |

The host's page for a hosted Space shows the same two choices with the same words, above "Start", whether or not the files fit the plan.
It applies to "All" and to "Newest files only"; with "No files" it means nothing.

- There is no estimate of the size here.
  Before a copy only Discord's names and sizes are known, and by them a photo can keep 20% or 100% of its size.
- The report at the end says what was measured: "1,204 images compressed, 1.3 GB saved."
- "Newest files only" judges each batch by what is really stored, so it brings more files by itself when they get smaller.
- The choice is `optimize_files` in the copy's options, off when absent, so paused and older copies go on as they were.
  A later copy starts with the last choice and applies it to new files only.
- The server has to know the option before the host's page or the app offers it, or it would be ignored without a word.
  `GET /hosted/move` says so with `can_optimize_files`, and `GET /discord-import` by having `optimize_files` in its options.
- To get originals back, the copy is removed and made again, while Discord still has them.

## Compress stored media, later

It sits in Space settings under Storage, below the numbers, and is one quiet row until somebody wants it.
It never starts by itself and nothing recommends it.

1. The row: "Compress stored media", with the hint "Re-encodes stored images to save space. Analysis changes nothing." and the button "Analyze".
   With a video transcoder it says "images and videos".
2. The check adds up what is stored as pictures, videos, sound and other files.
   It then shrinks 200 pictures in memory and throws the results away.
   They are drawn so that every stored byte is equally likely, and the range shown is two standard errors wide on each side.
   With fewer than 200 pictures it tries them all.
   A result counts only when it is whole and has the expected size, the same test the pass makes, so the check promises nothing the pass then refuses.
   The time comes from the same tries, rests included.
   "Stop" ends it without a result.
3. The result: "Images, 12 GB: saves about 3 to 4 GB in about 2 hours" and "Videos, 160 GB: saves about 60 to 80 GB in about 14 hours", with "Estimate based on 200 images and 40 videos." below.
   Without a transcoder the second line is "Videos, 160 GB: requires the video transcoder", with no number that cannot be had.
   Where both are worth it, "All", "Images" or "Videos" can be chosen.
   When it may be nothing at all it says "saves up to 300 MB".
   Retained originals have a row of their own, since they go completely and their size is known.
   When there is next to nothing to gain it says so and offers no button.
4. "Compress" asks first, by name: "Compress all images and videos?" or "Compress imported images?", then "Original files are permanently deleted. This cannot be undone." and "Runs in the background and takes about 16 hours."
5. While it runs: "Compressing: 4,120 of 18,000 images, 640 MB saved" with "Pause".
   At the end: "Compressed 6,300 images, 3.2 GB saved.", and the numbers above are read again.

"Analyze again" and the choice of files stay on the card after a check and while it is paused.
Choosing other files hides the result, because it is not about them.

Checking needs Manage server.
Starting needs Administrator, because it changes what other people sent and cannot be undone, and it goes into the audit log.

### Which files

All stored files, once an administrator has started it, including those people uploaded themselves and those in private messages.
A Space with a copied server also offers "Imported only"; those are the files marked `is_copied` that nobody here uploaded as well.
A file without an uploader is not enough: a person who deleted their account leaves such files too.
Because the id stays, emoji, sounds, boards, forwards, pins, saved messages and reports need no exception.

### How one file changes

1. The smaller file is made in memory, written as `<id>.small` and synced to the disk.
2. It is read back from there, decoded whole, and has to have the expected width and height.
3. One transaction sets its size, its type, the size before and the step.
4. The digest of the smaller file is compared once more, and only then the original goes, and an original kept from an upload with it.

Placing and removing hold one lock, and step 3 happens only while the row is still at the turn that began the work, so a second start or a pause in between changes nothing twice.

A stop before step 3 leaves the original in use and a stray small file, which the next look at it replaces.
A stop after step 3 leaves an original nobody needs, which going on removes and the daily scan for leftovers removes as well.
A message is never without its file, and room is needed for one file at a time.

### Kind to a Space in use

- One picture at a time, then a rest three times as long as it took, so about a quarter of one CPU.
  By the measured 0.35 s for an average picture, 20,000 pictures take about 8 hours.
- It takes memory only when nothing else is waiting for it, so an upload comes first.
- It waits while a copy, an export or a move runs, while the Space is read only, and when the disk is nearly full, and the row says what it waits for.
- It goes on by itself after a restart, from the place in its row.
- Where files are also kept in a second place, each change is one upload and one delete there.
- Backups made before keep the originals until they are replaced; docs/OPERATING.md says so.

## Videos

Video is most of the bytes of a server where people play games.
It is step 2 of the same pass, with the same check, the same `.small` file and the same row, done by the video transcoder: a program of its own, in a container of its own, off by default.
`crates/slimm-video-transcoder` is that program, and [deploy/README.md](../../deploy/README.md#compressing-stored-videos-optional-off-by-default) says how to switch it on.

### Why it is not inside the server

- x264 needs 280 to 500 MB for 1080p and was killed at the 256 MB a hosted Space has.
- Its licence does not allow linking it into the server.
- OpenH264 fits the memory, but smears text visibly (VMAF 77.5 on a screen recording).
- The server is at its size limit; asking the transcoder and keeping the books adds about 30 KB to it.

### What was measured first

H.264 made on the processor (x264, medium, CRF 21), 6 second clips, quality as VMAF against the posted file, where 95 or more was taken as "nobody notices".

| Clip | Saved | VMAF |
| --- | --- | --- |
| Game 1080p60, 50 Mbit/s | 81% | 95.1 |
| Game 1080p60, 25 Mbit/s | 65% | 95.2 |
| Game 1080p60, 12 Mbit/s | 30% | 95.9 |
| Camera 1080p30, 18 Mbit/s | 61% | 97.7 |
| Phone 1080p60, 24 Mbit/s | 48% | 96.7 |
| Phone 4K30, 45 Mbit/s | 34% | 99.7 |
| Screen recording | 72% | 96.5 |
| Game 720p60, 5 Mbit/s | 26% | 92.1, too low |
| 720p30 at 1.5 and 480p at 0.7 Mbit/s | grew by 74 and 95% | - |

`aq-mode 3` came after this table.
It raised a dark film clip and a screen recording a little, and the files are 6 to 20% larger than the table says.
The grain of a very dark, noisy film still gets smoother; a limit that keeps it (`-qmax 25`) made noisy clips 35 to 100% larger.

AV1 saved more on phone clips, but Safari plays it only with a decoder in hardware, and HEVC depends on hardware in most browsers.
H.264 in an mp4 is the only one that plays everywhere slim-m runs.

### Which videos

A video becomes H.264 at CRF 21 with more of the bits for dark parts (`aq-mode 3`), or at the matching setting of Intel's graphics, in an mp4.
Its sound is copied as it is, every picture keeps its own time, and size and turn stay.
It stays as it was sent when it

- has less than 0.12 bits per pixel already (15 Mbit/s for 1080p60, 7.5 for 1080p30),
- is HDR, 10 bit, transparent, interlaced or otherwise unusual,
- changes its size in the middle,
- would not become at least a quarter smaller,
- cannot be read whole, or
- needs more memory or place than the transcoder has, until somebody checks again with more.

A video with uneven times, such as a screen recording that rests, is made without B pictures.
With them an mp4 loses how long its last picture stays, and a recording that ended on a still screen came out seconds shorter.

The result takes its place only after it was played to its end and has the same length, size, turn, number of pictures and sound.

### What the check says of videos

The transcoder encodes three pieces of 250 pictures of up to 40 of the Space's own videos, drawn like the pictures, on the machine that would do the work, and throws them away.
Saving and time are what that says of the whole, and the range is again two standard errors wide on each side.
A video that would stay counts as nothing saved, and so does one that cannot be read.
A file that is missing or breaks the transcoder off twice counts the same, so one bad file does not cost the others their estimate.
When the transcoder does not answer, there is no number and the row says so.

### Between the server and the transcoder

The server sends one plain file over the private network and gets one back, or the word that it stays.
The transcoder never gets a key, a name, or a word about who posted it.
The digest of the result travels with it, and the server compares it before anything changes.
Every result ends with a small box of its own, `free` with `slim-end` in it, which players pass over; by it a server whose database is older than its files knows a whole smaller video from a cut one.

A transcoder that is away is waited for: "Waiting for the video transcoder."
One that goes away in the middle of a video twice, or gives back something wrong twice, is not asked about that video again until the next check, so one bad file never holds up the others.
A pause ends the work at once, and the video is begun anew later.

### Strangers' files

The transcoder decodes what anybody sent, so a hole in a decoder has to lead nowhere.
Each file gets an ffmpeg process of its own, which before it starts gives up

- the network: every call for a socket is refused,
- every file but its own folder, the programs and their libraries (Landlock, from Linux 5.13),
- every other process, and any new right,
- memory and file size past a limit that follows from the video, and time past a day or five minutes without a new picture.

The container around it has a read only root, no capability, no volume, no way out of the internal network, and no swap; the video lies in memory only.
ffmpeg is built with the parts the transcoder calls and nothing else.
On a kernel without Landlock the container's walls and the refused calls remain, and the transcoder's log says so.

### The licence

ffmpeg with x264 is under the GPL, version 2 or later, and is only started as a program, never linked.
The image carries the notice, Debian's source packages of both and the script that built ffmpeg from them.

### After a copy

A copy made as COMPRESSED on a server with a transcoder has its new videos made smaller afterwards, as a pass that begins by itself, only for the files that copy brought.
Without a transcoder they stay, and one that is set up later does not start on them by itself, because nobody was told.

## Hosted Spaces, designed, not built

A hosted Space has 256 MB and cannot start a program, so it needs one worker for each machine that all its Spaces share.
Nothing above stands in the way of that:

- The worker is this same transcoder with another door.
  Instead of a body over HTTP it takes an open descriptor over a local socket.
  The Space's own server opens its sealed file, writes the plain bytes into a pipe, and reads the result from a second one, so the worker never holds a key and never opens a Space's folder.
- The Space's server keeps doing everything that decides something: which file, the digest, the row, the end of the original.
  Its side is the same `ask`, so only the way to the transcoder is new.
- One file of one Space at a time for the machine, in turns between the Spaces, so a large one does not hold up the others.
  "Waiting for the video transcoder." is already what a Space says meanwhile.
- One cage for each file as above, started fresh, and nothing of one Space's file is left when the next one comes.
- A Space that sleeps is not woken for it, and one that is at it stays awake; whether that time costs its owner something has to be decided.
- The machine's supervisor gives the worker its share: idle class for processor and disk, and it stops for calls.
- Ordinary rented machines have no graphics for it.
  At two processors 186 GB are days of work, so the check's time matters there more than here.
- Before it is sold, a lawyer has to look at the H.264 patents and at the GPL for an image we run ourselves.

## What was shown for pictures

Shown on 2026-12-30, with generated pictures only:

- The release server and the script that drove it shared a container of 256 MB and 2 CPUs, copied 3,348 messages with 48 large photos as COMPRESSED while somebody wrote twice a second, and peaked at 227 MB.
  No message failed, and the slowest took 1.0 s.
- The later pass over the same files, as ORIGINAL first, was killed 12 times at random and then ended: 130 MB of 458 saved, exactly what the check had said, every one of 165 files read back whole, and no original left beside a smaller file.
  It peaked at 193 MB.
- PNG photos of 12 megapixels stayed as they were, as expected at that memory.
- Eight made-up game pictures at quality 90 with full colour scored 83 to 87 where halved colour scored 52 to 70, and look the same enlarged three times.
  They keep 25 to 55% of their size.
- Stopping at each step is tested with plain and sealed files.
- A backup made after the pass passed the drill, and the drill notices a damaged smaller file.

Still open:

- Real game pictures, which free collections hardly have.
- A pass with files in a second place, killed in between.
- An arm64 machine and slow storage.

## What was shown for videos

Shown on 2026-12-30 with NASA footage and generated clips, server and transcoder in containers with the limits of the compose file (2 processors, 3 GB for the transcoder, 512 MB for the server), without graphics:

- The check against what the pass then did, 24 videos of 1.4 GB:

  | Run | Said | Did |
  | --- | --- | --- |
  | Videos, plain files | 707 to 769 MB in 16 minutes | 734 MB in 14 |
  | 241 photos, plain files | 72 to 73 MB in 4.5 minutes | 72 MB in 5.7 |
  | Videos, sealed files | 708 to 750 MB in 11 minutes | 734 MB in 20 |

  The machine had other work, and in the sealed run far more of it during the pass than during the check.
  In the plain runs the transcoder had a normal processor share instead of its low one, so that this counted less.
  The transcoder steps back for other work, so a machine that gets busier needs longer than the check said.
- Disturbed 41 times while it worked, with plain and with sealed files: 22 times the server was killed, 11 times the transcoder, and 8 times it was paused.
  After every one of them every file opened, and at the end there was one file for each video and nothing left in the transcoder.
- A video whose transcoder was killed twice while it was at it stayed as it was sent, as it should, and the next check asked for it again.
- A file of rubbish, one that breaks off, one with holes, an HDR clip, a transparent one and one of 1 GB all came back byte for byte as they were sent.
- 4K at 45 Mbit/s took 2.1 GB of the transcoder's 3, and 87% went.
- The start as an app from before this sends it leaves every video alone.
- Graphics that the image has no driver for are tried, named in the log, and the processor does the work instead.
- Stopping at each step between the two forms of a file is tested with plain and sealed files, and so is a server whose database is older than its files.

Still open:

- Intel graphics with this transcoder: the only machine that has them was in use.
  Its settings follow earlier measurements with Quick Sync, and the first run on such a machine should be looked at.
- An arm64 machine: the image is built for it, and nobody has run it there.
- Clips from a real community; the ones above are footage and made-up games.
- Somebody who is in the middle of watching a video when it is replaced may have to start it again.

## Left out

- Lossless WebP for screenshots and stickers.
  With command line tools it left 21 and 46% where the present way leaves 76 and 80%, but the server has no such encoder, and neither its size nor who shows the result was checked.
- Gifs as animated WebP, which were 78 and 82% smaller, and the app plays those already.
- A smaller longest side or a lower quality, and any knob for them.
- Warnings, suggestions and a schedule.
