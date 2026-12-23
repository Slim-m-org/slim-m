# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A real voice call across two web clients, checked on both sides.

Every claim is checked twice over: once against what each client renders, and
once against what the SFU itself reports, because a roster that looks right is
not evidence that a track was ever published.

Rejoining a channel already left lives in e2e_voice_rejoin.py, split out to
stay under the file budget; it imports the helpers below rather than
duplicating them.
"""
import base64
import hashlib
import hmac
import json
import os
import time
import urllib.request

import e2e_api
import e2e_labels as L
from e2e_voice_thresholds import tile_line


# The window's top-left corner: hovering there opens nothing.
TOOLTIP_FREE_POINT = (1, 1)
TOOLTIP_GONE_SECONDS = 0.4
CALL_CLICKS = 3
CALL_OPEN_SECONDS = 5
CONNECTING_TEXTS = ("Connecting", "Negotiating audio")
AUDIO_ELEMENTS_JS = (
    "JSON.stringify([...document.querySelectorAll('audio')].map(e => ({"
    "paused: e.paused, muted: e.muted, volume: e.volume, tracks: e.srcObject ? "
    "e.srcObject.getAudioTracks().map(t => ({state: t.readyState, enabled: t.enabled, muted: t.muted}))"
    " : null})))")

def sfu_participants(room):
    """Ask the SFU itself who is connected, rather than trusting either UI."""
    def b64(b):
        return base64.urlsafe_b64encode(b).rstrip(b"=").decode()

    # Required rather than defaulted: e2e.sh always exports both, and a
    # guessable fallback would quietly sign tokens for whatever SFU answered.
    key = os.environ["LIVEKIT_API_KEY"]
    secret = os.environ["LIVEKIT_API_SECRET"].encode()
    now = int(time.time())
    header = b64(json.dumps({"alg": "HS256", "typ": "JWT"}).encode())
    payload = b64(json.dumps({
        "iss": key, "sub": "e2e", "nbf": now - 30, "exp": now + 300,
        "video": {"roomAdmin": True, "room": room}}).encode())
    sig = b64(hmac.new(secret, f"{header}.{payload}".encode(),
                       hashlib.sha256).digest())
    url = os.environ.get(
        "LIVEKIT_HTTP", f"http://localhost:{os.environ.get('E2E_LK_PORT', '7880')}")
    # e2e_api.py's Cloudflare UA workaround applies here too, if ever pointed off-localhost.
    req = urllib.request.Request(
        f"{url}/twirp/livekit.RoomService/ListParticipants",
        data=json.dumps({"room": room}).encode(),
        headers={"Authorization": f"Bearer {header}.{payload}.{sig}",
                 "Content-Type": "application/json",
                 "User-Agent": e2e_api.USER_AGENT})
    return json.load(e2e_api.urlopen(req)).get("participants", [])


def tracks_of(participant, source):
    return [t for t in participant.get("tracks", [])
            if t.get("source") == source]


def participants_with_mics(room_id, expected=2, timeout=25):
    """The room's participants, once every one of them is publishing a mic.

    "N in call" on screen means the client joined, which the SFU learns
    before the microphone track is published, so reading the roster the
    instant that label appears is a race the caller happens to win or lose.
    The plain-voice path won it and the DM path did not, which read as a DM
    bug rather than as the timing it was. Polling is what makes both honest;
    the assertions the callers run afterwards are unchanged, so a genuinely
    missing track still fails, just after a real wait rather than instantly.
    """
    deadline = time.time() + timeout
    parts = []
    while time.time() < deadline:
        parts = sfu_participants(room_id)
        if (len(parts) == expected
                and all(tracks_of(p, "MICROPHONE") for p in parts)):
            return parts
        time.sleep(0.25)
    return parts


def _click_channel_row(client, channel, timeout=90):
    """A plain `client.click(channel)` risks landing on the row's own
    kebab ('Manage <channel>') instead of the row, once the roster grows
    a participant count and the row's own text stops being an exact match
    ('lounge' becomes 'lounge\\n1') - `e2e_js.click`'s containment rule
    then prefers the kebab, since it sits nested inside the row's own
    tappable container, the same rule that correctly favours a reply's
    quote button over its enclosing row for a different search. Picking
    the row by its own name as a *prefix* sidesteps that rule entirely,
    without touching it and risking every other scenario that depends on
    it: `join_call`'s own first click of this channel worked precisely
    because the roster was still empty then, and this is that same click
    repeated once the roster is not.
    """
    client.tap(*channel_row_point(client, channel, timeout))
    client.settle(1.5)


def channel_row_point(client, channel, timeout=90):
    """Where the channel row's own text sits, found by prefix so the Manage kebab is never picked.

    Two reads in a row must agree: right after sign in the list above it is still filling, and a tap on the old spot hits nothing.
    """
    deadline = time.time() + timeout
    last = None
    while time.time() < deadline:
        at = next(((n["x"], n["y"]) for n in client.nodes()
                   if n["t"].lower().startswith(channel.lower())), None)
        if at is not None and at == last:
            return at
        last = at
        time.sleep(0.25)
    raise AssertionError(f"{client.name}: no row named {channel!r} held still")


def click_into_call(client, channel):
    """Clicks the voice channel row until the click lands, at most CALL_CLICKS times.

    Right after sign in the list can still move after the row held still, so a tap hits nothing.
    A new page address or new call text means it landed, and a landed click is never repeated:
    a second one can leave the call or open something else.
    """
    for _ in range(CALL_CLICKS):
        point = channel_row_point(client, channel)
        before = _call_signs(client)
        client.tap(*point)
        client.settle(1.5)
        if L.LEAVE_CALL in before:
            return
        deadline = time.time() + CALL_OPEN_SECONDS
        while True:
            if _call_signs(client) - before:
                return
            if time.time() >= deadline:
                break
            time.sleep(0.25)
    client.shot("call-never-opened")
    raise AssertionError(f"{client.name}: clicked {channel!r} {CALL_CLICKS} times and the call never opened "
                         f"(no {L.LEAVE_CALL!r}, no connecting screen, same page address)")


def _call_signs(client):
    """What the page shows of a call right now; anything new after a click means the click did something."""
    signs = {text for text in (L.LEAVE_CALL, *CONNECTING_TEXTS) if client.find(text)}
    signs.add(client.ev("location.href"))
    return signs


def join_call(a, b, room_id, channel=L.VOICE_CHANNEL):
    """Both clients into the same room, each publishing and subscribed.

    Clicking a voice channel joins it directly (PR #354 removed the join
    lobby), so the click that used to open a preview is the join itself, and
    the wait for L.IN_CALL is what proves the connect actually completed.
    """
    # Reached through the rail rather than by URL, which is also the only
    # end-to-end check that the rail is reachable at all: it published no
    # accessibility nodes until the shell stopped letting a modal barrier
    # block them, and nothing but a real run would have noticed.
    for c in (a, b):
        click_into_call(c, channel)
        c.wait_for(L.IN_CALL)

    for c in (a, b):
        c.wait_for("2 in call")
        c.shot("in-call")
    wait_for_tile(a, "Bob")
    wait_for_tile(b, "Alice")
    print("  both clients report 2 in call and show each other's tile")

    parts = participants_with_mics(room_id)
    assert len(parts) == 2, f"SFU has {len(parts)} participants, expected 2"
    for p in parts:
        mics = tracks_of(p, "MICROPHONE")
        assert p["state"] == "ACTIVE", f'{p["identity"]} is {p["state"]}'
        assert mics, f'{p["identity"]} published no microphone track'
        assert not mics[0].get("muted"), f'{p["identity"]} is muted on join'
        print(f'  {p["identity"][:13]} ACTIVE, mic published unmuted')
    # A publish whose answer was lost leaves the microphone open at the SFU and the page showing itself muted.
    for c, who in ((a, "Alice"), (b, "Bob")):
        try:
            c.wait_for(f"{who}, you, {L.MIC_ON}", timeout=20)
        except AssertionError:
            explain_silence(a, b, room_id)
            raise
    print("  and each client shows its own microphone open")


def wait_for_tile(client, who, timeout=30):
    """Waits for `who`'s call tile ("Bob, microphone on"), which a member row or a DM entry never reads like."""
    deadline = time.time() + timeout
    while time.time() < deadline:
        if tile_line([n["t"] for n in client.nodes()], who):
            return
        time.sleep(0.25)
    client.shot(f"no-tile-{who}")
    raise AssertionError(f"{client.name}: no call tile for {who!r}")


def _wait_until_gone(client, label, timeout=30):
    """Waits for a label to leave the tree, which `wait_for` cannot express.

    Returns nothing and raises on timeout, so a caller reads the same way
    round as `wait_for` does.
    """
    deadline = time.time() + timeout
    while time.time() < deadline:
        if client.find(label) is None:
            return
        time.sleep(0.25)
    client.shot(f"still-there-{label[:20].replace(' ', '-')}")
    raise AssertionError(f"{client.name}: {label!r} never went away")


def sfu_state(room_id):
    """One line per participant: who the SFU holds, in what state, with which tracks muted or not."""
    rows = []
    for p in sfu_participants(room_id):
        tracks = ",".join(f"{t.get('source')}{'(muted)' if t.get('muted') else ''}"
                          for t in p.get("tracks", []))
        rows.append(f"{p.get('identity', '?')[:13]} {p.get('state')} [{tracks}]")
    return "; ".join(rows) or "no participants"


def media_state(client):
    """What one page says about the audio it sends and receives, for a failure message.

    Installing the probe reloads the page and ends the call being explained, so a page without it reports its audio elements instead.
    """
    import e2e_audio

    try:
        if not client.ev("typeof window.__e2eAudio === 'object'"):
            return {"probe": "not installed", "audio_elements": json.loads(client.ev(AUDIO_ELEMENTS_JS) or "[]")}
        probe = e2e_audio.AudioProbe(client)
        return {"listening": probe.listening(), "senders": probe.senders(),
                "received_bytes_in_3s": probe.received_over(3)}
    except Exception as err:  # a dead page must not hide the failure being explained
        return {"unreadable": str(err)}


def call_view(client):
    """What one page shows of the call: the reconnecting banner and each tile's own words.

    A page whose own tile reads muted while the SFU holds its microphone open, or
    whose banner is up, explains a ring that never lit better than the audio does.
    """
    try:
        tiles = [n["t"].replace("\n", " ") for n in client.nodes()
                 if L.MIC_ON in n["t"] or ", muted" in n["t"]]
        return {"reconnecting": client.find(L.RECONNECTING_CALL) is not None,
                "tiles": tiles}
    except Exception as err:  # a dead page must not hide the failure being explained
        return {"unreadable": str(err)}


def explain_silence(a, b, room_id):
    """Prints what the SFU and each page held when a speaking check timed out."""
    if room_id:
        print(f"    SFU at the failure: {sfu_state(room_id)}")
    for client in (a, b):
        print(f"    {client.name} at the failure: {json.dumps(media_state(client))}")
        print(f"    {client.name} shows: {json.dumps(call_view(client))}")


def audio_actually_arrives(a, b, room_id=None):
    """Sound crossing the SFU, rather than tracks merely being present.

    `join_call` already proves both participants are ACTIVE with an unmuted
    microphone track published. That is presence and plumbing, and it is what
    every voice check here was until this one: two people can satisfy all of
    it with no audio getting through at all - an ICE path that failed over to
    nothing, a codec both ends refused, a capture device producing silence.

    Chrome runs with `--use-fake-device-for-media-stream`, which generates a
    real tone rather than silence, so asserting the speaking indicator lights
    exercises the whole chain: capture, encode, the SFU, decode, LiveKit's own
    voice-activity detection, and that state reaching the roster.

    Each client is asked about the *other* one, which is the load-bearing part.
    A participant's own speaking state is computed from its own local audio
    level and would light with the network unplugged; only the remote one
    proves media crossed the room. A generous timeout because voice-activity
    detection needs a moment of audio before it reports anything.

    Reading a failure here: `join_call` runs immediately before and has already
    asserted both participants are ACTIVE at the SFU with unmuted microphone
    tracks. So a failure at this step is not "the call broke" - it is tracks
    present and no audio detected across them, which is either media genuinely
    not flowing or LiveKit's voice-activity detection never firing on Chrome's
    synthetic tone. The client half is not a suspect: the speaking threshold
    passes any level at the default sensitivity, so this reduces to whatever
    the SFU reports.
    """
    try:
        a.wait_for(f"Bob{L.SPEAKING}", timeout=45)
        b.wait_for(f"Alice{L.SPEAKING}", timeout=45)
    except AssertionError:
        explain_silence(a, b, room_id)
        raise
    a.shot("audio-arrives")
    print("  each client hears the other: the speaking ring lit on both")


def share_screen(client, other, room_id):
    """Publish a screen track, and see the other side told about it.

    The browser is started with a capture source pre-selected, so the picker
    the operating system would raise never appears; everything after that is
    the app's own path. PR #348 removed the in-call quality dialog this used
    to click through ("Balanced"): quality is read from saved Voice settings
    now, so a click on Share a screen calls getDisplayMedia directly with no
    further interaction, on web where `screenShareNeedsSource` is false.
    A viewer subscribes nothing until they press Watch on the sharer's tile, so
    the other side presses it before looking for the share's own tile.
    """
    client.click(L.SHARE_SCREEN, settle=1)

    deadline = time.time() + 45
    shared = None
    while time.time() < deadline:
        for p in sfu_participants(room_id):
            if tracks_of(p, "SCREEN_SHARE"):
                shared = p
                break
        if shared:
            break
        time.sleep(0.25)
    assert shared, "no screen-share track ever reached the SFU"
    print(f'  {shared["identity"][:13]} is publishing a screen track')

    client.wait_for(L.SHARING_NOTICE)
    client.shot("sharing-screen")
    # e2e_voice_ui imports this module, so the import waits until a call needs it.
    import e2e_voice_ui
    e2e_voice_ui.watch_streams(other)
    other.wait_for(f"{client.name.capitalize()}'s screen")
    other.shot("peer-sharing-screen")
    print("  the sharing client says so on screen, and the viewer is shown the share once they watch it")

    client.click(L.STOP_SHARING, settle=1)
    deadline = time.time() + 30
    while time.time() < deadline:
        live = [p for p in sfu_participants(room_id)
                if tracks_of(p, "SCREEN_SHARE")]
        if not live:
            break
        time.sleep(0.25)
    assert not [p for p in sfu_participants(room_id)
                if tracks_of(p, "SCREEN_SHARE")], "the screen track stayed up"
    print("  and stopping it takes the track down")


def _mute_flags(room_id):
    return {p["identity"][:13]: p["tracks"][0].get("muted", False)
            for p in sfu_participants(room_id) if p.get("tracks")}


def _wait_mute_flags(room_id, satisfied, failure, timeout=20):
    """The SFU's per-participant muted flags once [satisfied] accepts them.

    Polled rather than slept on: the flag lands a round trip after the click.
    """
    return e2e_api.wait_until(lambda: _mute_flags(room_id), satisfied,
                              failure, timeout)


def mute_propagates(a, b, room_id):
    """One side mutes and the SFU reflects it, then the mute is undone.

    Muting is a persisted preference, not a per-call toggle: leaving a call
    muted carries `microphoneEnabled: false` into VoiceController's next
    `join` (see voice_screen.dart's own doc comment), so a mute left standing
    here would silently carry into whatever call this same client joins
    next, publishing no microphone track at all rather than a muted one.
    Unmuting before returning is this scenario cleaning up after itself, the
    same shape leave_call's own trailing leave already does for the rail.
    """
    a.click(L.MUTE, exact=True)
    muted = _wait_mute_flags(room_id, lambda m: any(m.values()),
                             "no participant reads as muted")
    assert not all(muted.values()), f"both read as muted: {muted}"
    b.shot("peer-muted")
    print(f"  exactly one side muted: {muted}")

    a.click(L.UNMUTE)
    # An empty dict is a dropped track, so it is not accepted as unmuted.
    _wait_mute_flags(room_id, lambda m: bool(m) and not any(m.values()),
                     "still reads as muted, or nobody is publishing a mic track")
    print("  and unmuting clears it, so the next call this client joins starts unmuted")


def mute_actually_silences(a, b, room_id=None):
    """Muting stops the sound, not just the flag.

    `mute_propagates` asserts the SFU's own muted bit flips, which is the
    client having said so. It is not the same claim as no audio arriving: a
    track marked muted that still carries frames, or a second capture path
    left publishing, would satisfy every assertion there and be audible to
    everyone in the room. Nothing checked the difference until the speaking
    indicator became something a test could read.

    So this mutes and waits for the other client to stop hearing it, then
    unmutes and waits for it to come back. Each half matters: the first
    catches audio that outlives the flag, and the second catches a mute that
    never releases - a microphone that stays dead after unmuting is the worse
    bug of the two, and one a test that only muted would miss entirely.

    Leaves the client unmuted, as `mute_propagates` does and for the reason
    its own doc gives: a mute left standing carries into the next call.
    """
    try:
        a.wait_for(f"Bob{L.SPEAKING}", timeout=45)

        # Whole word: with bob's microphone off the page shows only Unmute, and a loose match turned it on instead.
        b.click(L.MUTE, exact=True)
        _wait_until_gone(a, f"Bob{L.SPEAKING}", timeout=30)
        a.shot("peer-muted-and-silent")
        print("  muting stops the sound, not just the flag")

        b.click(L.UNMUTE)
        a.wait_for(f"Bob{L.SPEAKING}", timeout=45)
    except AssertionError:
        b.shot("muting-failed")
        explain_silence(a, b, room_id)
        raise
    print("  and unmuting brings it back, so the mute released the microphone")


def canvas_keeps_call_controls(client, room_id, channel=L.VOICE_CHANNEL):
    """Opening the canvas from inside a call must not cost the call its own
    controls - the owner's own report, and the reason #460 built one shared
    dock. `ConversationPane`'s stage ternary still swaps `VoiceScreen` out
    entirely the instant the canvas opens (home_shell.dart), so the call's
    controls can only still be on screen if the *canvas's own* dock carries
    them: `CanvasCallDock` renders a call row only when the canvas's own
    channel matches the call's, which is why this opens the canvas from the
    voice channel's own wide header rather than the text channel the other
    canvas scenarios in this run use.

    Deliberately never closes the canvas before returning. It did once, and
    that one extra `Client.click(L.CLOSE_CANVAS)` made the very next
    scenario's own `Leave call` click - a real, correctly-found
    `flt-tappable` node, unrelated to the semantics-exposure bug
    `canvas_object_context_menu.dart`'s own fix closed - silently do
    nothing for anywhere between a few seconds and over twenty, reproduced
    across several clean runs. `leave_call` (the next scenario) still
    proves hanging up works, from the ordinary call screen; what this
    scenario needs to prove is only that mute and hang-up survive the
    canvas opening, which the dock while it is still open already answers
    without ever triggering `ConversationPane`'s stage swap back.
    """
    # Run alone there is no earlier join; the header offers the canvas either way.
    if not client.find(L.IN_CALL):
        client.click(channel)
        client.wait_for(L.IN_CALL)
    # e2e_voice_ui imports this module, so the import waits until a call needs it.
    import e2e_voice_ui
    e2e_voice_ui.open_canvas(client)
    # "Canvas," not "no objects": the canvas scenarios leave objects here.
    client.wait_for("Canvas,")
    client.wait_for(L.MUTE)
    client.wait_for(L.LEAVE_CALL)
    client.shot("canvas-with-call-dock")
    print(f"  {client.name}: mute and leave call stayed reachable "
          f"with the canvas open")

    client.click(L.MUTE, exact=True)
    _wait_mute_flags(room_id, lambda m: any(m.values()),
                     "muting from inside the canvas's own dock never reached the SFU")
    client.wait_for(L.UNMUTE)

    client.click(L.UNMUTE)
    _wait_mute_flags(room_id, lambda m: bool(m) and not any(m.values()),
                     "unmuting from inside the canvas's own dock never reached the SFU")
    print(f"  {client.name}: mute still reaches the SFU with the canvas open")


def _tap_label(client, label, settle=1.0):
    """A raw coordinate tap, bypassing `e2e_js.click`'s own DOM search.

    'Leave call' renders with a doubled accessible text - `Tooltip` and
    `Semantics` both contribute "Leave call" into one node with no
    `aria-label` attribute of its own, `named||textContent` in NODES()
    falls through to the doubled `textContent` - and `click()`'s own
    candidate search can resolve that to an inert ancestor: no exception,
    `.click()` genuinely called on something, and nothing happens.
    Confirmed live, not guessed at: the SFU never saw bob's own disconnect
    after exactly this shape of click. A direct tap at the label's own
    coordinates is the same fallback `client.click()` already reaches for
    on an outright miss, used here unconditionally instead of hoping for
    a hit.
    """
    # A pointer resting on the button shows its tooltip, a second node with the same label that a tap there misses.
    client.hover(*TOOLTIP_FREE_POINT, settle=TOOLTIP_GONE_SECONDS)
    n = client.wait_for(label)
    client.tap(n["x"], n["y"])
    client.settle(settle)


def leave_call(a, b, room_id=None):
    """Both sides leave: the drop to 1 proves the count, then a real empty room.

    The room's own doc claims an empty room, but until `room_id` is
    threaded through only the *screen* ever said so - a clean disconnect's
    own signalling to the SFU is not instant, and nothing here polled it.
    When given, waits out that gap directly rather than leaving it for
    whichever later scenario happens to be the first to actually depend
    on the room being empty (`rejoin_after_leaving` is).

    One retry, not a shrug, on bob's own half: his second leave in this
    session (his first is inside the media-slot scenario's own rejoin
    cycle) has been seen to leave the SFU reporting him ACTIVE well past a
    first 25-second wait. Retapping only if `L.LEAVE_CALL` is still on his
    own screen too - if his client already believes it left, clicking a
    button no longer there would only raise a worse error than the one
    this retry exists to recover from.
    """
    _tap_label(a, L.LEAVE_CALL, settle=8)
    b.wait_for("1 in call")
    b.shot("peer-left")
    print("  the remaining client dropped to 1 in call")
    # A lingering call here reads as "in call" on b's own rail summary too,
    # which would let the next scenario's own IN_CALL wait pass on nothing.
    _tap_label(b, L.LEAVE_CALL, settle=4)
    if room_id is not None:
        parts = _wait_for_empty_room(room_id, timeout=25)
        if parts and b.find(L.LEAVE_CALL):
            _tap_label(b, L.LEAVE_CALL, settle=4)
        if parts:
            parts = _wait_for_empty_room(room_id, timeout=25)
        assert not parts, f"the room is not actually empty at the SFU: {parts}"
    print("  and the remaining client leaves too, so no call is left open")


def _wait_for_empty_room(room_id, timeout):
    deadline = time.time() + timeout
    parts = sfu_participants(room_id)
    while parts and time.time() < deadline:
        time.sleep(0.25)
        parts = sfu_participants(room_id)
    return parts

