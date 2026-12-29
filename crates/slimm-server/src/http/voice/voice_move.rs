// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Moving someone from one voice call to another (decision 0071).

use axum::extract::{Path, State};
use axum::http::StatusCode;
use serde::Deserialize;

use super::super::AppState;
use super::super::error::ApiError;
use super::super::escalation::escalation_guard;
use super::super::extract::{AuthedLimited, Json, WRITE};
use super::super::in_process::FromInside;
use super::super::messages::parse_uuid;
use super::super::post_commit::after_commit;
use super::super::role_ladder::Ladder;
use super::voice_held;
use super::voice_sent::{Askers, Sent, turned_away};
use crate::hub::Event;
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::{Channel, NEUTRAL_ROOM_NAME};
use crate::voice::VoiceError;

#[derive(Deserialize)]
pub(super) struct MoveRequest {
    to_channel_id: String,
}

/// Needs `MOVE_MEMBERS` and `VIEW_CHANNEL` in both calls, and the person
/// to be on the source call and allowed into the destination. Moving someone
/// else takes them out of their call, so it is gated like a voice kick,
/// except on the Discord-compatible API: there a bot moves whoever may enter
/// the destination, however high they stand (docs/discord-compat/design.md),
/// and lends its own Connect for this one stay to who only lacks that.
pub(super) async fn move_participant(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path((channel_id, user_id)): Path<(String, String)>,
    FromInside(is_inside): FromInside,
    State(state): State<AppState>,
    Json(req): Json<MoveRequest>,
) -> Result<StatusCode, ApiError> {
    let from_id = ChannelId(parse_uuid(&channel_id)?);
    let target = UserId(parse_uuid(&user_id)?);
    let to_id = ChannelId(parse_uuid(&req.to_channel_id)?);
    if from_id == to_id {
        return Err(ApiError::BadRequest("that person is already in this call"));
    }
    if !state.voice.is_enabled() {
        return Err(ApiError::NotConfigured(
            "this server has no voice configured",
        ));
    }

    let needed = Permissions::VIEW_CHANNEL.union(Permissions::MOVE_MEMBERS);
    let mut mover_held = Permissions::NONE;
    for id in [from_id, to_id] {
        mover_held = state.store.permissions_in_channel(ctx.user_id, id).await?;
        if !mover_held.contains(needed) {
            return Err(ApiError::Forbidden);
        }
    }
    if state.store.is_bot(target).await? {
        return Err(ApiError::Conflict(
            "bots cannot be moved, ask it to join the other call",
        ));
    }
    if ctx.user_id != target && !is_inside {
        let caller_granted = state
            .store
            .granted_permissions_in_channel(ctx.user_id, from_id)
            .await?;
        let target_granted = state
            .store
            .granted_permissions_in_channel(target, from_id)
            .await?;
        escalation_guard(caller_granted, target_granted)?;
        Ladder::of(&state, ctx.user_id)
            .await?
            .reach_member(&state, target)
            .await?;
    }
    let from = voice_channel(&state, from_id).await?;
    let to = voice_channel(&state, to_id).await?;

    let reachable = Permissions::VIEW_CHANNEL.union(Permissions::CONNECT);
    let target_held = state.store.permissions_in_channel(target, to_id).await?;
    let is_lent = is_inside
        && mover_held.contains(Permissions::CONNECT)
        && voice_held::may_be_lent(&state, target, target_held).await?;
    if !is_lent && !target_held.contains(reachable) {
        return Err(ApiError::Conflict("that person cannot join that channel"));
    }

    let on_source = participants(&state, from_id).await?;
    if !on_source.contains(&target) {
        return Err(ApiError::Conflict("that person is not in this call"));
    }
    let on_destination = participants(&state, to_id).await?;
    if to.room.user_limit > 0 && on_destination.len() as i64 >= to.room.user_limit {
        return Err(ApiError::Conflict("that call is full"));
    }
    let askers = Askers {
        store: &state.store,
        voice: &state.voice,
        modules: Some(&state),
    };
    let sent = Sent {
        user: target,
        from: from_id,
        to: &to,
        coming: 0,
    };
    if let Some(why) = turned_away(askers, sent, &on_destination).await? {
        return Err(why);
    }

    let mover = state.store.user_profile(ctx.user_id).await?;
    let moved_by_name = mover.map(|u| u.display_name).unwrap_or_default();

    match state.voice.remove_participant(from_id, target).await {
        Ok(()) => {}
        Err(VoiceError::Unavailable) => {
            return Err(ApiError::NotConfigured(
                "this server has no voice configured",
            ));
        }
        Err(VoiceError::Internal(err)) => {
            tracing::warn!(%err, "could not take a moved participant out of their call");
            return Err(ApiError::Unavailable);
        }
    }

    // After the removal, which ends the person's earlier permit, and before their app hears of it.
    if is_lent {
        state.voice.move_permits().offer(target, to_id);
    }

    let recorded = state
        .store
        .record_voice_move(
            ctx.user_id,
            target,
            &format!("{} to {}", from.id.0, to.id.0),
        )
        .await;
    after_commit("the voice move history entry", recorded);
    state.hub.publish(Event::VoiceMoved {
        user_id: target,
        from_channel_id: from_id,
        to_channel_id: to_id,
        to_channel_name: to.name,
        moved_by_id: ctx.user_id,
        moved_by_name,
    });
    Ok(StatusCode::NO_CONTENT)
}

async fn voice_channel(state: &AppState, id: ChannelId) -> Result<Channel, ApiError> {
    state
        .store
        .channel(id)
        .await?
        .filter(Channel::hosts_call)
        .ok_or(ApiError::BadRequest("that is not a voice channel"))
}

async fn participants(state: &AppState, id: ChannelId) -> Result<Vec<UserId>, ApiError> {
    match state.voice.list_participants(id).await {
        Ok(list) => Ok(list.into_iter().map(|p| p.user_id).collect()),
        Err(VoiceError::Unavailable) => Err(ApiError::NotConfigured(
            "this server has no voice configured",
        )),
        Err(VoiceError::Internal(err)) => {
            tracing::warn!(%err, "could not list a voice call");
            Err(ApiError::Unavailable)
        }
    }
}

/// The lobby a room came from, which the server's managers name, or the neutral name without one.
async fn lobby_name(state: &AppState, lobby: Option<ChannelId>) -> anyhow::Result<String> {
    let lobby = match lobby {
        Some(id) => state.store.channel(id).await?,
        None => None,
    };
    Ok(lobby.map_or_else(|| NEUTRAL_ROOM_NAME.to_owned(), |c| c.name))
}

/// Writes the kick into the moderation history; kicking yourself is leaving, not moderation.
pub(super) async fn record_kick(
    state: &AppState,
    actor: UserId,
    target: UserId,
    channel_id: ChannelId,
) -> anyhow::Result<()> {
    if actor == target {
        return Ok(());
    }
    let channel = state.store.channel(channel_id).await?;
    let name = match channel {
        // A temporary room is named after its owner, and the log outlives the account.
        Some(room) if room.room.is_room() => Some(lobby_name(state, room.room.lobby_id).await?),
        other => other.map(|c| c.name),
    };
    state
        .store
        .record_voice_kick(actor, target, name.as_deref().filter(|n| !n.is_empty()))
        .await?;
    Ok(())
}
