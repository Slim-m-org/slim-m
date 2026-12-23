# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Losing Speak closes the microphone for good; losing the device does not.

Bob talks, the server takes Speak away and gives it back while the client could
still be retrying the microphone the SFU just dropped. Alice must hear nothing
until bob presses the button, and his button must say muted all along. Then the
capture itself ends, as an unplugged microphone does, and has to come back with
nobody pressing anything.
"""
import os
import time

import e2e_audio
import e2e_labels as L
from e2e_api import wait_until
from e2e_voice import sfu_participants, tracks_of

SPEAK = 1 << 12
HEARD_ABOVE_DB = -45.0
MEASURE_SECONDS = 2
TAKEN_SECONDS = 1.5
# A publish the SFU ignored times out after 10 s, so a client that still wants the microphone reopens it about 11 s in.
SILENT_SECONDS = float(os.environ.get("E2E_REVOKE_SILENT_SECONDS", "13"))

END_CAPTURE = """(function(){
  var live = window.__e2eAudio.captures.filter(t => t.readyState === 'live');
  live.forEach(t => { t.stop(); t.dispatchEvent(new Event('ended')); });
  return live.length;})()"""


def _microphones(room_id, identity):
    """The live microphone tracks the SFU holds for `identity`."""
    return [t for p in sfu_participants(room_id) if p["identity"] == identity
            for t in tracks_of(p, "MICROPHONE") if not t.get("muted")]


def _shown_muted(client):
    return client.find(L.UNMUTE) is not None and client.find(L.MUTE, exact=True) is None


def _level_of_bob(alice):
    """The level of the one stream alice plays; a republish keeps the browser's old track id, so the SFU's cannot find it."""
    streams = {e["stream"] for e in alice.wait_for_streams(1)}
    assert len(streams) == 1, f"alice plays {len(streams)} streams in a call of two"
    return e2e_audio.speech_level(alice.measure(streams.pop(), MEASURE_SECONDS), 1)


def _hears_bob(alice, when, timeout=20):
    """Waits for bob's voice, both as bytes on the wire and as sound out of alice's page."""
    began = time.monotonic()
    while True:
        before = alice.inbound()[0]
        level = _level_of_bob(alice)
        received = alice.inbound()[0] - before
        if level > HEARD_ABOVE_DB and received > 0:
            break
        assert time.monotonic() - began < timeout, \
            f"{when}: alice does not hear bob: {level:.1f} dB, {received} bytes"
    print(f"  {when}: alice hears bob at {level:.1f} dB, {received} audio bytes in {MEASURE_SECONDS} s")


def _stays_silent(alice, b, room_id, bob_id, seconds):
    """Watches the SFU, the wire and the button together, so a microphone open for a moment is caught."""
    before = alice.inbound()[0]
    began = time.monotonic()
    while time.monotonic() - began < seconds:
        took = time.monotonic() - began
        assert not _microphones(room_id, bob_id), \
            f"bob's microphone is live at the SFU {took:.1f} s after Speak came back"
        assert _shown_muted(b), f"bob's button does not say muted {took:.1f} s after Speak came back"
        time.sleep(0.25)
    received = alice.inbound()[0] - before
    print(f"  Speak is back for {seconds:.0f} s: no live microphone at the SFU, "
          f"{received} audio bytes reached alice, bob's button says Unmute")
    assert received == 0, f"alice received {received} bytes of audio nobody pressed for"


def only_a_press_reopens_after_a_revoke(a, b, admin, room_id, bob_id):
    """Runs inside a call of two with both microphones open and the audio probe installed."""
    channel_id = room_id.removeprefix("channel-")
    speak = f"/channels/{channel_id}/overwrites/member/{bob_id}"
    alice, bob = e2e_audio.AudioProbe(a), e2e_audio.AudioProbe(b)
    try:
        _hears_bob(alice, "before")

        admin.call("PUT", speak, {"allow": 0, "deny": SPEAK})
        began = time.monotonic()
        wait_until(lambda: _microphones(room_id, bob_id), lambda live: not live,
                   "the SFU still has bob's microphone after Speak was taken")
        b.wait_for(L.CANNOT_SPEAK, timeout=10)
        assert not b.find(L.MUTE, exact=True), "bob's button still shows an open microphone"
        print(f"  Speak taken: silent and the button says so within {time.monotonic() - began:.1f} s")
        b.shot("speak-taken")
        time.sleep(max(0.0, TAKEN_SECONDS - (time.monotonic() - began)))

        admin.call("DELETE", speak)
        print(f"  Speak given back {time.monotonic() - began:.1f} s after it was taken")
        b.wait_for(L.UNMUTE, timeout=10)
        _stays_silent(alice, b, room_id, bob_id, SILENT_SECONDS)
        b.shot("speak-given-back")

        b.click(L.UNMUTE, settle=0)
        b.wait_for(L.MUTE)
        _hears_bob(alice, "after a press")

        opened = len(bob.getusermedia_calls())
        assert b.ev(END_CAPTURE), "bob's page has no live capture to end"
        ended = time.monotonic()
        wait_until(lambda: len(bob.getusermedia_calls()), lambda n: n > opened,
                   "a lost microphone was never opened again", timeout=30)
        wait_until(lambda: _microphones(room_id, bob_id), bool, "it was never published again")
        print(f"  capture ended: open again by itself {time.monotonic() - ended:.1f} s later")
        _hears_bob(alice, "after the lost microphone")
        assert b.find(L.MUTE, exact=True), "bob's button does not show the microphone on"
    finally:
        admin.status("DELETE", speak)
