# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Three people, two screen shares at once, judged by decoded video.

Alice and bob share while carol, a third browser, only watches. Carol must see
both streams as decoded, non-black video; focusing one and returning to all
must work; and when one sharer stops the other must carry on. Each sharer
decodes their own preview and the other's share.

A video counts only if it is a share tile, decodes new frames across two
samples, and is not black: measured in the headless capture (2026-10-18,
960x540 on a 32x18 luminance grid) a live share has mean 100-104 and spread
16-25, a black frame has mean 0 and spread 0. The bars sit a fifth of the way
up, so a dim real share passes and a black or flat-filled tile does not.
"""
import os
import time

import e2e_audio
import e2e_browsers
import e2e_labels as L
import e2e_voice_ui as ui
from e2e_voice import join_call, sfu_participants, tracks_of
from e2e_voice_thresholds import growing_streams

NOT_BLACK_MEAN = 20.0  # live share 100-104, black 0
MIN_SPREAD = 4.0  # live share 16-25, flat fill 0
ALICE_SCREEN = "Alice's screen"
BOB_SCREEN = "Bob's screen"
# A video must decode new frames across this long to count as live.
FRESH_SECONDS = 2.0
# Longer than the cull's 3s dwell plus LiveKit's 1.5s settings debounce.
HIDDEN_WINDOW_SECONDS = 4.0


def _sharing(room_id):
    return [p["identity"] for p in sfu_participants(room_id)
            if tracks_of(p, "SCREEN_SHARE")]


def _share_sids(room_id):
    """{identity: SCREEN_SHARE track sid} as the SFU reports them."""
    return {p["identity"]: tracks_of(p, "SCREEN_SHARE")[0]["sid"]
            for p in sfu_participants(room_id) if tracks_of(p, "SCREEN_SHARE")}


def _wait_sharing(room_id, count, timeout=45):
    deadline = time.time() + timeout
    while time.time() < deadline:
        if len(_sharing(room_id)) == count:
            return
        time.sleep(0.25)
    raise AssertionError(
        f"expected {count} sharer(s) at the SFU, saw {len(_sharing(room_id))}")


def share_tiles(videos, sids):
    """Only the share tiles: a remote track the SFU names as a known share (its msid), or a local capture."""
    return [v for v in videos
            if v.get("display") or any(sid in v.get("sfu", "") for sid in sids)]


def _decoding(v):
    return (v["width"] > 0 and v["frames"] > 0 and v["mean"] > NOT_BLACK_MEAN
            and v["spread"] > MIN_SPREAD)


def live_videos(probe, sids, fresh_seconds=FRESH_SECONDS):
    """Share tiles that decode non-black frames and keep decoding new ones.

    Two samples `fresh_seconds` apart: a frozen last frame has frames > 0 and
    a bright mean forever, so only an increasing decoded-frame count is alive.
    """
    first = {v["index"]: v for v in share_tiles(probe.videos(), sids)}
    time.sleep(fresh_seconds)
    live = []
    for v in share_tiles(probe.videos(), sids):
        was = first.get(v["index"])
        if _decoding(v) and was and v["frames"] > was["frames"] \
                and was["stream"] == v["stream"]:
            live.append(v)
    return live


def wait_for_videos(probe, sids, count, timeout=45):
    deadline = time.time() + timeout
    seen = []
    while time.time() < deadline:
        seen = live_videos(probe, sids)
        if len(seen) == count:
            streams = [v["stream"] for v in seen]
            assert len(set(streams)) == count, \
                f"{probe.client.name}: {count} tiles but streams {streams}: " \
                f"one stream rendered more than once"
            return seen
    probe.client.shot(f"not-{count}-live-videos")
    raise AssertionError(
        f"{probe.client.name}: expected {count} live video(s), saw "
        f"{len(seen)} of {probe.videos()}")


def _own_preview_and_the_other(probe, sids, own_id):
    """The sharer's local capture plus the other's share from the SFU, never their own sent back."""
    seen = wait_for_videos(probe, list(sids.values()), 2)
    local = [v for v in seen if v.get("display")]
    remote = [v for v in seen if not v.get("display")]
    other = next(sid for who, sid in sids.items() if who != own_id)
    assert len(local) == 1, f"{probe.client.name}: {len(local)} local previews in {seen}"
    assert len(remote) == 1 and other in remote[0]["sfu"], \
        f"{probe.client.name}: the remote tile is not the other's share: {seen}"


def _area(video):
    return video["boxW"] * video["boxH"]


def _hidden_shares_stop_decoding(c, pc, every):
    """In a text channel only the mini player's one feed may keep decoding."""
    visible = pc.inbound_frames()
    time.sleep(HIDDEN_WINDOW_SECONDS)
    running = growing_streams(visible, pc.inbound_frames())
    assert len(running) >= 2, f"only {len(running)} inbound videos were decoding before the switch"
    c.click(L.TEXT_CHANNEL, settle=8, fixed=True)
    first = pc.inbound_frames()
    time.sleep(HIDDEN_WINDOW_SECONDS)
    after = pc.inbound_frames()
    assert after, "the page reported no inbound videos in the text channel, so decoding could not be judged"
    growing = growing_streams(first, after)
    print(f"  carol in a text channel: {len(growing)} of {len(after)} "
          f"inbound videos still decoding")
    assert len(growing) <= 1, f"hidden shares kept decoding: {growing}"
    c.click(L.VOICE_CHANNEL, settle=2)
    wait_for_videos(pc, every, 2)
    print("  and returning to the lounge decodes both again")


def two_shares_reach_a_third_viewer(a, b, server, secret, admin_api,
                                    sign_in, room_id, bob_id):
    e2e_browsers.register(server, admin_api, "carol", secret)
    wav = os.path.join(e2e_browsers.work_dir(), "fake-voice.wav")
    with e2e_audio.installed(a), e2e_audio.installed(b), \
            e2e_browsers.browser("carol", wav) as c:
        _three_way(a, b, c, server, secret, sign_in, room_id, bob_id)


def _smallest(videos, sids):
    """The share drawn smallest, as (sid, area)."""
    areas = {sid: max(_area(v) for v in share_tiles(videos, [sid])) for sid in sids}
    sid = min(areas, key=areas.get)
    return sid, areas[sid]


def _three_way(a, b, c, server, secret, sign_in, room_id, bob_id):
    e2e_audio.install(c)
    sign_in(c, server, "carol", secret)
    e2e_browsers.dismiss_welcome(c)
    join_call(a, b, room_id)
    c.click(L.VOICE_CHANNEL)
    c.wait_for("3 in call")
    pa, pb, pc = (e2e_audio.AudioProbe(x) for x in (a, b, c))
    try:
        a.click(L.SHARE_SCREEN, settle=6)
        b.click(L.SHARE_SCREEN, settle=6)
        _wait_sharing(room_id, 2)
        sids = _share_sids(room_id)
        every = list(sids.values())
        ui.watch_streams(c, 2)
        ui.watch_streams(a)
        ui.watch_streams(b)
        seen = wait_for_videos(pc, every, 2)
        print("  carol decodes both shares: "
              + ", ".join(f"{v['width']}x{v['height']} mean {v['mean']:.0f} "
                          f"spread {v['spread']:.0f} frames {v['frames']}"
                          for v in seen))
        c.wait_for(ALICE_SCREEN)
        c.wait_for(BOB_SCREEN)
        # Decision 0114, amended 2026-12-29: a browser cannot tell whether the screen holds slim-m, so the preview is asked for.
        for sharer in (a, b):
            sharer.click(L.SHOW_PREVIEW, settle=2)
        alice_id = next(who for who in sids if who != bob_id)
        _own_preview_and_the_other(pa, sids, alice_id)
        _own_preview_and_the_other(pb, sids, bob_id)
        print("  alice and bob each decode their own preview and the other's share")

        # The newest share already takes the big slot (decision 0114) and either may arrive last, so focus the small one.
        labels = {sid: BOB_SCREEN if who == bob_id else ALICE_SCREEN for who, sid in sids.items()}
        sid, before = _smallest(wait_for_videos(pc, every, 2), every)
        focus = f"Focus {labels[sid]}"
        ui.open_share_menu(c, labels[sid], focus)
        c.click(focus, settle=2)
        c.wait_for(labels[sid])
        after = max(_area(v) for v in share_tiles(wait_for_videos(pc, every, 2), [sid]))
        print(f"  focusing {labels[sid]}: its video {before} -> {after} px")
        assert after > before * 1.1, "focusing a share did not enlarge it"
        # Focusing pins a share rather than hiding the rest (decision 0114), so the other keeps playing.
        for label in labels.values():
            c.wait_for(label)
        print("  and the other share keeps playing beside it")

        _hidden_shares_stop_decoding(c, pc, every)

        a.click(L.STOP_SHARING, settle=4)
        _wait_sharing(room_id, 1)
        left = wait_for_videos(pc, [sids[bob_id]], 1)
        print(f"  alice stopped: carol still decodes bob's share "
              f"(frames {left[0]['frames']})")
        assert _sharing(room_id) == [bob_id], _sharing(room_id)
    finally:
        for who in (a, b):
            if who.find(L.STOP_SHARING):
                who.click(L.STOP_SHARING, settle=3)
        ui.leave_if_in_call(a, b, c)
