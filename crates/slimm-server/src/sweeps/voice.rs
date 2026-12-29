// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Background sweeps for voice calls, rooms, and rings.

use futures_util::StreamExt;

use super::{spawn_recorded_sweep, spawn_sweep, spawn_while_busy};
use crate::store::Store;
use crate::{hub, store, voice};

/// How often stale voice calls are swept from the in-memory activity map.
const CALL_SWEEP_INTERVAL: std::time::Duration = std::time::Duration::from_secs(10);

/// Runs the stale-voice-call sweep in the background; see [`spawn_sweep`].
///
/// A deployment with no SFU configured never has anything to sweep, so this is
/// safe to spawn unconditionally.
pub(crate) fn spawn_call_sweep(store: store::Store, voice: voice::VoiceService, hub: hub::Hub) {
    let alarm = voice.call_work().clone();
    let calls = voice.clone();
    spawn_while_busy(
        CALL_SWEEP_INTERVAL,
        alarm,
        move || calls.has_call_work(),
        move || {
            let store = store.clone();
            let voice = voice.clone();
            let hub = hub.clone();
            async move {
                sweep_voice_calls(&store, &voice, &hub).await;
            }
        },
    );
}

/// One pass of [`spawn_call_sweep`]: evicts stale calls, then ends what they were the last on.
pub async fn sweep_voice_calls(store: &Store, voice: &voice::VoiceService, hub: &hub::Hub) {
    let stale = sweep_stale_voice_calls(voice, hub).await;
    let channels: std::collections::BTreeSet<_> = stale.iter().map(|(_, c)| *c).collect();
    for channel_id in channels {
        voice::finish_answered_call(store, hub, voice, channel_id).await;
    }
    crate::voice_session_sweeps::close_stale_sessions(store, hub, &stale).await;
    crate::voice_session_sweeps::retry_deferred_reopens(store, voice).await;
    for call in voice.tidy_running_calls(std::time::Instant::now()) {
        if let Err(err) = store.forget_running_call(&call).await {
            tracing::warn!(%err, "could not forget a call that is over");
        }
    }
}

/// Takes up what the calls from before this start are, or forgets them where the switch is off.
pub(crate) async fn resume_running_calls(
    store: &Store,
    voice: &voice::VoiceService,
) -> anyhow::Result<()> {
    let calls = voice.encrypted_calls();
    if calls.level() == crate::config::EncryptedCalls::Off {
        return store.forget_all_running_calls().await;
    }
    calls.resume(store.running_calls().await?, std::time::Instant::now());
    voice.call_work().ring();
    Ok(())
}

/// How often call history past its retention is deleted (decision 0066).
pub(super) const CALL_HISTORY_SWEEP_INTERVAL: std::time::Duration =
    std::time::Duration::from_secs(60 * 60);

/// Runs the call history retention sweep in the background; see [`spawn_recorded_sweep`].
pub(crate) fn spawn_call_history_sweep(store: store::Store) {
    let sweep_store = store.clone();
    let name = "call_history";
    spawn_recorded_sweep(sweep_store, name, CALL_HISTORY_SWEEP_INTERVAL, move || {
        let store = store.clone();
        async move { run_call_history_sweep_pass(&store).await }
    });
}

/// One pass of the call history retention sweep, callable without the timer.
pub async fn run_call_history_sweep_pass(store: &store::Store) {
    match store.sweep_voice_events().await {
        Ok(swept) => super::record_sweep_run(store, "call_history", swept as i64).await,
        Err(err) => tracing::warn!(%err, "could not sweep old call history"),
    }
}

/// How often emptied temporary voice rooms are looked for; the webhook
/// usually removes them first, so this only catches a missed one.
const ROOM_SWEEP_INTERVAL: std::time::Duration = std::time::Duration::from_secs(60);

/// Runs the empty-room sweep in the background; see [`spawn_sweep`].
pub(crate) fn spawn_room_sweep(store: store::Store, voice: voice::VoiceService, hub: hub::Hub) {
    spawn_sweep(ROOM_SWEEP_INTERVAL, move || {
        let (store, voice, hub) = (store.clone(), voice.clone(), hub.clone());
        async move {
            crate::room_cleanup::sweep_empty_rooms(&store, &voice, &hub).await;
        }
    });
}

/// One pass of the stale-call sweep, evicting every call whose heartbeat has
/// gone stale as of now and whose media the SFU does not vouch for.
pub async fn sweep_stale_voice_calls(
    voice: &voice::VoiceService,
    hub: &hub::Hub,
) -> Vec<(crate::ids::UserId, crate::ids::ChannelId)> {
    sweep_stale_voice_calls_at(voice, hub, std::time::Instant::now()).await
}

/// [`sweep_stale_voice_calls`] with an explicit clock.
///
/// Split out of [`spawn_call_sweep`]'s loop, and `pub` rather than private,
/// so a test can drive the real coupling between
/// [`voice::VoiceService::sweep_stale_calls_at`] and
/// [`voice::VoiceService::remove_participant`] against a controlled clock,
/// rather than re-implementing the loop and risking the copy drifting from
/// what actually runs.
///
/// Publishes [`hub::Event::VoiceActivityChanged`] for every evicted
/// `(user, channel)` pair regardless of whether the best-effort SFU removal
/// below it succeeds: the eviction is already the real transition, committed
/// by [`voice::VoiceService::sweep_stale_calls_at`] before this ever runs, so
/// bystanders are told up front rather than behind the removal round trips.
/// A member who rejoined before their removal went out is left in the call
/// and out of the returned list, so their new session is not closed.
///
/// The removals themselves fan out with bounded concurrency. Each is a real
/// HTTP POST to LiveKit, so a blip that expires many heartbeats in one tick
/// would otherwise serialise N round trips end to end; [`STALE_SWEEP_CONCURRENCY`]
/// collapses that burst without opening an unbounded number of connections at
/// once (SRV6).
pub async fn sweep_stale_voice_calls_at(
    voice: &voice::VoiceService,
    hub: &hub::Hub,
    now: std::time::Instant,
) -> Vec<(crate::ids::UserId, crate::ids::ChannelId)> {
    let stale = voice.sweep_stale_calls_at(now).await;
    for call in &stale {
        hub.publish(hub::Event::VoiceActivityChanged {
            channel_id: call.channel_id,
        });
    }
    let wall_now_ms = crate::store::now_ms();
    futures_util::stream::iter(stale)
        .map(|call| async move {
            let (user_id, channel_id) = (call.user_id, call.channel_id);
            let last_beat_ms = wall_now_ms - call.age_at(now).as_millis() as i64;
            match voice
                .remove_stale_participant(channel_id, user_id, last_beat_ms)
                .await
            {
                Ok(true) => tracing::info!(
                    %channel_id,
                    "removed a voice participant with no recent heartbeat"
                ),
                Ok(false) => {
                    tracing::info!(
                        %channel_id,
                        "kept a stale voice participant who rejoined before the removal"
                    );
                    return None;
                }
                Err(voice::VoiceError::Unavailable) => {}
                Err(voice::VoiceError::Internal(err)) => tracing::warn!(
                    error = %err,
                    %user_id,
                    %channel_id,
                    "failed to remove a stale voice participant"
                ),
            }
            Some((user_id, channel_id))
        })
        .buffer_unordered(STALE_SWEEP_CONCURRENCY)
        .filter_map(std::future::ready)
        .collect()
        .await
}

/// How many stale-participant removals the sweep runs at once. A burst that
/// expires many heartbeats in one tick is rare, so this only has to keep that
/// burst from serialising while staying well under a thundering herd of
/// simultaneous connections to the SFU.
const STALE_SWEEP_CONCURRENCY: usize = 16;

/// How often an outstanding DM call ring is checked for having gone past
/// [`voice::RING_TIMEOUT`]. Short, the same reasoning [`CALL_SWEEP_INTERVAL`]
/// gives: this bounds how long a caller can sit alone on an open SFU room
/// after nobody answered, so the interval is part of that bound rather than
/// housekeeping on its own schedule.
const RING_SWEEP_INTERVAL: std::time::Duration = std::time::Duration::from_secs(2);

/// Runs the stale-call-ring sweep in the background; see [`spawn_sweep`].
///
/// A deployment with no SFU configured, or one that never rings, never has
/// anything to sweep, so this is safe to spawn unconditionally.
pub(crate) fn spawn_ring_sweep(
    voice: voice::VoiceService,
    hub: hub::Hub,
    store: Store,
    push: crate::push::PushSender,
) {
    let rings = voice.rings();
    let alarm = rings.alarm().clone();
    spawn_while_busy(
        RING_SWEEP_INTERVAL,
        alarm,
        move || !rings.is_empty(),
        move || {
            let voice = voice.clone();
            let hub = hub.clone();
            let store = store.clone();
            let push = push.clone();
            async move {
                sweep_stale_call_rings(&voice, &hub, &store, &push).await;
            }
        },
    );
}

/// One pass of the stale-call-ring sweep: every ring nobody answered inside
/// [`voice::RING_TIMEOUT`] is ended, and the caller's own SFU participant -
/// left dangling in a room they may well have joined alone while it rang -
/// is released.
///
/// A distinct sweep from [`sweep_stale_voice_calls`] rather than folded into
/// it: a heartbeat going stale means a participant's own connection went
/// quiet, which says nothing about whether anybody else ever joined them.
/// This one instead asks "did a call that was never joined by a second
/// person ever get answered", the condition the owner actually flagged as
/// wasting resources - a caller sitting alone with a perfectly live
/// heartbeat is exactly the case [`sweep_stale_voice_calls`] cannot see.
pub async fn sweep_stale_call_rings(
    voice: &voice::VoiceService,
    hub: &hub::Hub,
    store: &Store,
    push: &crate::push::PushSender,
) {
    sweep_stale_call_rings_at(voice, hub, store, push, std::time::Instant::now()).await;
}

/// [`sweep_stale_call_rings`] with an explicit clock, `pub` for the same
/// testing reason [`sweep_stale_voice_calls_at`] is.
pub async fn sweep_stale_call_rings_at(
    voice: &voice::VoiceService,
    hub: &hub::Hub,
    store: &Store,
    push: &crate::push::PushSender,
    now: std::time::Instant,
) {
    for stale in voice.rings().sweep_stale_at(now) {
        let (channel_id, ring_id, caller_id) = (stale.channel_id, stale.ring_id, stale.caller_id);
        // The caller never joined, so nobody was rung and there is no room to release.
        if !stale.announced {
            hub.publish(hub::Event::CallRingEnded {
                channel_id,
                ring_id,
                outcome: voice::CallRingOutcome::Canceled,
            });
            continue;
        }
        // Someone else is with the caller, so the call goes on and nobody missed it.
        let live = voice
            .in_call_at(channel_id, now)
            .iter()
            .any(|user| *user != caller_id);
        if live {
            hub.publish(hub::Event::CallRingEnded {
                channel_id,
                ring_id,
                outcome: voice::CallRingOutcome::Answered,
            });
            continue;
        }
        hub.publish(hub::Event::CallRingEnded {
            channel_id,
            ring_id,
            outcome: voice::CallRingOutcome::TimedOut,
        });
        // The missed call: the one outcome that used to leave no trace.
        voice::record_finished_call(
            store,
            hub,
            &voice::push_if_heard(push, stale.heard),
            channel_id,
            ring_id,
            caller_id,
            voice::CallRingOutcome::TimedOut,
        )
        .await;
        match voice.remove_participant(channel_id, caller_id).await {
            Ok(()) => {
                tracing::info!(
                    %channel_id,
                    "released a dm call room nobody answered before the ring timed out"
                );
                // They may have still been on an earlier answered call, which their own hangup can no longer end.
                voice::finish_answered_call(store, hub, voice, channel_id).await;
            }
            Err(voice::VoiceError::Unavailable) => {}
            Err(voice::VoiceError::Internal(err)) => tracing::warn!(
                error = %err,
                %channel_id,
                "failed to release an unanswered dm call room"
            ),
        }
    }
}
