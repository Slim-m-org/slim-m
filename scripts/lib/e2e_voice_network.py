# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A client whose network drops mid-call comes back into it on its own.

Split out of e2e_voice.py for its review budget; it imports the helpers
there rather than duplicating them.
"""
import os
import time

import e2e_audio
import e2e_labels as L
from e2e_voice import (_tap_label, audio_actually_arrives, join_call,
                       participants_with_mics, sfu_participants)

DROP_SECONDS = int(os.environ.get("E2E_DROP_SECONDS", "90"))
EVICTED_GRACE = 3
RECOVERY_SECONDS = int(os.environ.get("E2E_RECOVERY_SECONDS", "90"))
SIGNAL_CUT_SECONDS = int(os.environ.get("E2E_SIGNAL_CUT_SECONDS", "60"))
SOUND_SECONDS = 5
# The fake microphone's tone measures about 0.07 of audio energy a second; silence measures none.
SOUND_ENERGY = 0.05


def _timeline(a, b, room_id, seconds):
    """Prints what each side believes once a second-ish, so a failure says who evicted whom.

    Alice's count alone proves nothing: her roster is held while her call
    restarts, so it reads 2 through the whole outage. Her banner coming down
    is what says her side is back.
    """
    deadline = time.time() + seconds
    while time.time() < deadline:
        parts = sfu_participants(room_id)
        states = ",".join(p["state"] for p in parts)
        a_in = a.find("2 in call") is not None
        b_in = b.find("2 in call") is not None
        repairing = a.find(L.RECONNECTING_CALL) is not None
        print(f"    t={int(time.time() % 1000)} sfu=[{states}] "
              f"alice sees 2={a_in} reconnecting={repairing} bob sees 2={b_in}")
        if len(parts) == 2 and a_in and b_in and not repairing:
            return True
        time.sleep(1)
    return False


def _stay_offline_until_evicted(room_id):
    """Seconds offline and whether the SFU dropped alice: waits for the drop, then a moment past it.

    The drop has to outlast the SFU's own patience for the case to be the one
    that matters, a seat already given away, so it waits on that rather than
    on a clock that is only ever too long or too short. DROP_SECONDS is the
    most it will wait.
    """
    began = time.time()
    evicted = False
    while time.time() - began < DROP_SECONDS and not evicted:
        evicted = len(sfu_participants(room_id)) < 2
        time.sleep(EVICTED_GRACE if evicted else 0.25)
    return time.time() - began, evicted


def _leave(a, b):
    a.go_online()
    for c in (a, b):
        if c.find(L.LEAVE_CALL):
            _tap_label(c, L.LEAVE_CALL, settle=4)


def rejoins_after_a_network_drop(a, b, room_id, channel=L.VOICE_CHANNEL):
    """Alice loses her network for a while; once it returns she is back with no tap.

    Asserts audio both ways afterwards, since a reconnect that restores the
    roster and leaves the media path dead looks healthy on a roster.
    """
    a.arm_media_cut()
    join_call(a, b, room_id, channel)
    try:
        a.go_offline(media=True)
        held, evicted = _stay_offline_until_evicted(room_id)
        print(f"  alice was offline for {held:.0f}s, evicted by the SFU: {evicted}")
        assert evicted, f"the SFU still held alice after {held:.0f}s offline, so the rejoin case was never reached"
        a.go_online()
        print("  alice is back online, waiting for the call to recover")
        ok = _timeline(a, b, room_id, RECOVERY_SECONDS)
        a.shot("after-network-drop")
        b.shot("after-network-drop-peer")
        assert ok, "alice never rejoined the call after her network came back"
        parts = participants_with_mics(room_id)
        assert len(parts) == 2, f"SFU has {len(parts)} participants, expected 2"
        audio_actually_arrives(a, b, room_id)
        print("  alice is back in the call and audio flows both ways")
    finally:
        _leave(a, b)


def _sound_arrives_without_signalling(a, b):
    """Reads Alice's incoming stats: her ring for Bob is drawn from the signalling that is cut."""
    energy = e2e_audio.AudioProbe(a).energy_over(SOUND_SECONDS)
    assert energy >= SOUND_ENERGY, \
        f"alice got {energy:.4f} of audio energy in {SOUND_SECONDS}s without signalling"
    b.wait_for(f"Alice{L.SPEAKING}", timeout=45)
    print(f"  sound still arrives both ways, alice's audio energy rose {energy:.3f}")


def stays_in_while_only_signalling_is_cut(a, b, room_id, channel=L.VOICE_CHANNEL):
    """Alice loses HTTP and WebSocket while media flows: she keeps her seat, and ends in one clean call."""
    with e2e_audio.installed(a):
        join_call(a, b, room_id, channel)
        try:
            a.go_offline()
            began = time.time()
            while time.time() - began < SIGNAL_CUT_SECONDS:
                parts = sfu_participants(room_id)
                assert len(parts) == 2, \
                    f"the SFU dropped a seat {time.time() - began:.0f}s into a cut that left media up"
                time.sleep(1)
            _sound_arrives_without_signalling(a, b)
            a.go_online()
            assert _timeline(a, b, room_id, RECOVERY_SECONDS), \
                "the call never settled after the signalling came back"
            parts = participants_with_mics(room_id)
            assert len(parts) == 2, f"SFU has {len(parts)} participants, expected 2"
            audio_actually_arrives(a, b, room_id)
            a.shot("after-signal-cut")
            print(f"  alice stayed in through {SIGNAL_CUT_SECONDS}s without signalling")
        finally:
            _leave(a, b)
