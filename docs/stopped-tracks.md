# Stopped tracks in a call

What a call must do so that a stopped screen share or a replaced camera gives its memory back.

## The rule

LiveKit's client stops a published track with `removeTrack`, which only empties the sender.
WebRTC keeps the send stream and its encoders for as long as the media section (the transceiver) is alive, on every platform, browsers included.
`FreeingPeerConnection` (`client/packages/rtc/lib/src/freeing_peer_connection.dart`) therefore stops the section of every removed track, except the one that carries the others (see the first trap).
The next offer closes the section, and the next track uses its place again, so the session description stays the same size however often somebody shares.

`buildRoomWithStartBitrate` puts it around every connection of a call, and it has to stay the outermost wrapper.
It covers everything that goes through `removeTrack`: screen shares and their sound, a second codec, and a camera published again at another size.
Turning the camera off only mutes it, so its section and encoder stay for the next time.

## Traps

- **The first section in an offer's `a=group:BUNDLE` must never be stopped.**
  All sections share its transport, and WebRTC drops that transport with it: both data channels end, and nothing this person sends arrives any more, while the call still says it is connected.
  Usually that section is the one for data, which nobody stops.
  But LiveKit makes its first offer 20 ms after joining, or only at the first publish when the server asks for that, so a microphone, camera or share published by then comes first.
  `bundleCarrierOf` (`bundle_carrier.dart`) reads the section from each offer, before `getLocalDescription()` knows it, and the wrapper leaves that one open with nothing to send.
  While an offer is being made nobody knows its first section yet, so whatever is taken off meanwhile waits for the next offer.
  At most one section per connection stays this way, and with it the encoders of its last track, until the call ends.
  Switching its encodings off, or taking the track off and setting it to inactive, did not end those encoders on Linux.
- On Linux and Windows `getTransceivers()` throws while the connection still holds a stopped section, because the plugin and its Dart side spell that state differently.
  The wrapper notes the sections as they are added, and nothing else may list them there.
- On iOS and macOS the plugin knows a section by its mid, which a new section does not have until its first offer is set.
  All new ones share the same empty id, so a stop by the id from `addTransceiver` could end somebody's camera instead.
  The wrapper looks the section up again there, and waits for a later offer while it has no mid.
- LiveKit 2.13.2 cannot finish publishing a second codec on desktop: it asks for the capabilities of `tracktype.video`, which the plugin refuses.
  The section it had added stays behind and LiveKit forgets it, so the wrapper stops it at the next offer.
- In a browser every sender has the same id, so an emptied one is known by having no track.
- In a browser a new section has no mid until its first offer is set, and the plugin throws when asked for it.
  Asking anyway while an offer is made breaks every first track of a call.
- On Linux with AMD graphics each stopped screen share still leaves one graphics context behind: about 30 MB of graphics memory and 3 threads, until the app closes.
  Over 20 shares the app's graphics memory went from 164 to 769 MB, and in 0.175 to 782 MB.
  The names of the threads point to the screen capture inside the prebuilt `libwebrtc.so` (`EglDmaBuf`), so nothing in this repository can free it; that needs a repair in the build of that library.

## Giving the memory back on Linux

glibc keeps much of what many threads freed, so the encoders' memory would stay with the app.
`FreedMemory` (`client/packages/rtc/lib/src/freed_memory.dart`) calls `malloc_trim(0)` once, 5 seconds after the last of several stops: a share, or the whole call.
A trim takes about 20 ms, so it runs in an isolate of its own, never on the interface thread.
A system without that function (musl, or anything but Linux) is left alone, and Linux says so once in the log.
Fixed limits for the allocator (`M_MMAP_THRESHOLD`, `M_TRIM_THRESHOLD`) were tried instead and left out: they cost kernel time on every video frame.

A software-drawn window that redraws all the time, with 24 threads that had just freed about 280 MB:

| | frames more than 25 ms apart | longest gap |
|---|---|---|
| no trim | 0 in 18 tries | 20 ms |
| trim in its own isolate | 0 in 18 tries | 20 ms |
| trim on the interface thread | 9 in 9 tries | 44 ms |

A listener in a LiveKit call that trimmed 24 times heard no gap, and no sound had to be made up.
glibc holds the lock of one arena at a time while it trims it.
A thread that shares its arena with all of the freed memory can wait for the whole trim, up to 22 ms; with 16 arenas the longest wait was under 3 ms.

## Measured

Linux, AMD graphics, 1080p60 shares of a moving picture to one viewer, in one call.

| | without | with |
|---|---|---|
| memory after 1 share | 323 MB | 241 MB |
| memory after 20 shares | 2,774 MB | 478 MB |
| encoder threads after 20 shares | 180 | 0 |
| session description after 20 shares | 69,830 bytes | 4,793 bytes |

Linux, NVIDIA graphics, 720p30 shares encoded on the card.

| | without | with |
|---|---|---|
| graphics memory the app keeps after 1 share | 652 MB | 0 |
| graphics memory the app keeps after 2 shares | 1,192 MB | 0 |
| graphics memory during the second share | 1,193 MB | 718 MB |
