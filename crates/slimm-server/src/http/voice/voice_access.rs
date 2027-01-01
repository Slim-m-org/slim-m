// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Ends a call for whoever a role, member-role or overwrite change just took View or Connect from,
//! and for a device whose sessions were all revoked.
//! A LiveKit token cannot be revoked, so without this they stay in the room until the heartbeat sweep.

use futures_util::StreamExt;
use futures_util::stream;
use tokio::sync::broadcast::Receiver;
use tokio::sync::broadcast::error::{RecvError, TryRecvError};
use tokio::task::JoinHandle;

use super::super::AppState;
use super::voice_take_out::{put_out, take_out};
use super::{voice_grants, voice_held, voice_join_gates};
use crate::arrange::Arrange as _;
use crate::hub::{Event, moves_permissions};
use crate::ids::{ChannelId, DeviceId, UserId};
use crate::permissions::Permissions;
use crate::voice::{RoomParticipant, VoiceError};

/// What being on a channel's call needs, the same pair the heartbeat and the token require.
const IN_CALL: Permissions = Permissions::VIEW_CHANNEL.union(Permissions::CONNECT);

/// How many evictions run at once after one change.
const EVICT_CONCURRENCY: usize = 8;

/// Subscribes before the task starts, so a change published after this call is never missed.
pub fn spawn_voice_access_watch(state: AppState) -> JoinHandle<()> {
    let events = state.hub.subscribe();
    crate::blocking::detached(watch(state, events))
}

async fn watch(state: AppState, mut events: Receiver<Event>) {
    let mut seen_epoch = state.hub.permissions_epoch();
    loop {
        let relevant = match events.recv().await {
            // An event published without a bump (see `Hub::publish_keeping_permissions`) is no change.
            Ok(event) => moves_permissions(&event) && state.hub.permissions_epoch() != seen_epoch,
            // A missed event may have been a revoke, so a lag re-checks everyone too.
            Err(RecvError::Lagged(_)) => true,
            Err(RecvError::Closed) => return,
        };
        if !relevant {
            continue;
        }
        // A burst (a reorder, a bulk role change) is answered by one pass.
        loop {
            match events.try_recv() {
                Ok(_) | Err(TryRecvError::Lagged(_)) => {}
                Err(TryRecvError::Empty) => break,
                Err(TryRecvError::Closed) => return,
            }
        }
        seen_epoch = state.hub.permissions_epoch();
        evict_who_lost_access(&state).await;
    }
}

/// Removes from the SFU everyone on a call who no longer holds View and Connect in its channel,
/// and pushes the new Speak and Use Canvas grants of everyone who stays.
///
/// Passes run one at a time: one that overlapped another's push would compare against grants
/// the SFU is about to replace, and send nothing.
pub async fn evict_who_lost_access(state: &AppState) {
    let _pass = state.voice.access_pass().await;
    let mut lost = Vec::new();
    let mut staying = Vec::new();
    for (user_id, channel_id) in on_a_call(state) {
        match voice_held::to_stay(state, user_id, channel_id).await {
            Ok(held) if held.contains(IN_CALL) => staying.push((user_id, channel_id, held)),
            Ok(_) => lost.push((user_id, channel_id)),
            Err(err) => tracing::warn!(%err, "could not re-check a voice participant's access"),
        }
    }
    stream::iter(lost)
        .for_each_concurrent(EVICT_CONCURRENCY, |(user_id, channel_id)| {
            cut_off(state, user_id, channel_id)
        })
        .await;
    stream::iter(staying)
        .for_each_concurrent(EVICT_CONCURRENCY, |(user_id, channel_id, held)| {
            voice_grants::push_if_changed(state, user_id, channel_id, held)
        })
        .await;
}

/// Everyone on a call by either record: a heartbeat, or the join webhook of a member who never beat.
pub(super) fn on_a_call(state: &AppState) -> Vec<(UserId, ChannelId)> {
    let mut calls = state.voice.calls();
    calls.extend(state.voice.live_state().everyone_present());
    calls.arrange_by_key(|(user, channel)| (user.0, channel.0));
    calls.dedup();
    calls
}

/// Drops the call of someone whose own heartbeat was just refused for lost access.
///
/// The heartbeat is the proof they are in the room, so they are removed even
/// when no earlier heartbeat was on record for a pass to have found.
pub(in crate::http) async fn evict_refused_heartbeat(
    state: &AppState,
    user_id: UserId,
    channel_id: ChannelId,
) -> bool {
    let is_out = take_out(state, channel_id, user_id, "they lost access").await;
    if is_out {
        tracing::info!(%channel_id, "removed a voice participant who lost access");
    }
    is_out
}

/// [`evict_refused_heartbeat`] for a permission change, which the moderation log hears of. Only
/// for somebody who was on the call, since anybody may send a heartbeat to any channel.
pub(super) async fn cut_off(state: &AppState, user_id: UserId, channel_id: ChannelId) {
    if !on_a_call(state).contains(&(user_id, channel_id)) {
        evict_refused_heartbeat(state, user_id, channel_id).await;
        return;
    }
    if !put_out(state, channel_id, user_id, "they lost access").await {
        return;
    }
    tracing::info!(%channel_id, "removed a voice participant who lost access");
    if let Err(err) = state
        .store
        .record_voice_access_lost(user_id, channel_id)
        .await
    {
        tracing::warn!(%err, %channel_id, "could not write who lost access to a call");
    }
}

/// Removes someone the SFU just let in who holds no View and Connect in the channel, whose
/// token's device is signed out, who is past the room's user limit, or whom a lock or a module's
/// join hook turns away, answering whether they stay.
///
/// The SFU renews every token it accepts, so one minted before the access or the session went
/// still joins; this is the check a join by that token never otherwise meets. A join on such a
/// token also gets the grants the member holds now, not the ones the token was minted with.
pub(in crate::http) async fn evict_join_without_access(
    state: &AppState,
    user_id: UserId,
    channel_id: ChannelId,
    holder: Option<&str>,
) -> bool {
    let epoch = state.hub.permissions_epoch();
    let (access, held) = match voice_held::to_stay(state, user_id, channel_id).await {
        Ok(held) if held.contains(IN_CALL) => (true, Some(held)),
        Ok(_) => (false, None),
        Err(err) => {
            tracing::warn!(%err, "could not check a voice participant's access as they joined");
            (true, None)
        }
    };
    let stays = access && keeps_a_live_device(state, user_id, channel_id, holder).await;
    let stays = stays && !super::voice_rooms::past_user_limit(state, channel_id, user_id).await;
    let stays = stays && !voice_join_gates::refuses_renewed_join(state, user_id, channel_id).await;
    if stays && super::voice_one_call::end_unchosen(state, user_id, channel_id).await {
        return false;
    }
    if !access {
        put_out(state, channel_id, user_id, "they joined without access").await;
    } else if !stays {
        evict_refused_heartbeat(state, user_id, channel_id).await;
    } else if held.is_some() {
        push_current_grants(state, user_id, channel_id, epoch).await;
    }
    stays
}

/// Pushes the grants held now, since the checks of a join took long enough for a change to land;
/// one that lands during the push is caught by the epoch and pushed again.
async fn push_current_grants(state: &AppState, user_id: UserId, channel_id: ChannelId, epoch: u64) {
    let Ok(held) = state
        .store
        .permissions_in_channel(user_id, channel_id)
        .await
    else {
        return;
    };
    voice_grants::push_for_renewed_token(state, user_id, channel_id, held).await;
    if state.hub.permissions_epoch() == epoch {
        return;
    }
    if let Ok(fresh) = state
        .store
        .permissions_in_channel(user_id, channel_id)
        .await
    {
        voice_grants::push_if_changed(state, user_id, channel_id, fresh).await;
    }
}

async fn keeps_a_live_device(
    state: &AppState,
    user_id: UserId,
    channel_id: ChannelId,
    holder: Option<&str>,
) -> bool {
    match state.store.live_device_ids(user_id).await {
        Ok(live) => held_by_live_device(state, channel_id, holder, &live),
        Err(err) => {
            tracing::warn!(%err, "could not check a voice participant's sessions as they joined");
            true
        }
    }
}

/// Ends each call of `user_id`'s that a device with no live session left joined.
pub(in crate::http) async fn evict_calls_without_live_device(state: &AppState, user_id: UserId) {
    let mut channels = state.voice.live_state().channels_of(user_id);
    channels.extend(
        state
            .voice
            .calls()
            .into_iter()
            .filter(|(user, _)| *user == user_id)
            .map(|(_, channel)| channel),
    );
    channels.arrange_by_key(|channel| channel.0);
    channels.dedup();
    if channels.is_empty() {
        return;
    }
    let live = match state.store.live_device_ids(user_id).await {
        Ok(live) => live,
        Err(err) => {
            tracing::warn!(%err, "could not read which devices are still signed in");
            return;
        }
    };
    for channel_id in channels {
        let listed = match state.voice.list_participants(channel_id).await {
            Ok(listed) => listed,
            Err(VoiceError::Unavailable) => return,
            Err(VoiceError::Internal(err)) => {
                tracing::warn!(%err, %channel_id, "could not list a call to end a signed-out device's place in it");
                continue;
            }
        };
        let signed_out = |p: &RoomParticipant| {
            p.user_id == user_id
                && !held_by_live_device(state, channel_id, p.holder.as_deref(), &live)
        };
        if listed.iter().any(signed_out) {
            evict_refused_heartbeat(state, user_id, channel_id).await;
        }
    }
}

/// Whether the token a participant joined with was minted on a device that still holds a session.
fn held_by_live_device(
    state: &AppState,
    channel_id: ChannelId,
    holder: Option<&str>,
    live: &[DeviceId],
) -> bool {
    match holder {
        Some(holder) => live
            .iter()
            .any(|device| state.voice.holder_tag(channel_id, *device).as_deref() == Some(holder)),
        // A token from before holder tags names no device, so only a wholly signed-out account is refused.
        None => !live.is_empty(),
    }
}
