// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Keeps what a member on a call may publish at the SFU in step with their Speak and Use Canvas
//! rights. A token fixes both when it is minted, so a change after that has to be pushed.

use axum::http::StatusCode;

use super::super::AppState;
use super::super::error::ApiError;
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::voice::{Grants, VoiceError};

/// Pushes the grants `held` allows unless the SFU is already known to hold them.
pub(in crate::http) async fn push_if_changed(
    state: &AppState,
    user_id: UserId,
    channel_id: ChannelId,
    held: Permissions,
) {
    let grants = grantable(state, user_id, channel_id, held).await;
    if !state
        .voice
        .asked_calls()
        .grants_match(user_id, channel_id, grants)
    {
        push(state, user_id, channel_id, grants).await;
    }
}

/// Pushes the grants `held` allows whatever the SFU is thought to hold, for a connection that
/// came in on a renewed token whose grants are the ones it was first minted with.
pub(in crate::http) async fn push_for_renewed_token(
    state: &AppState,
    user_id: UserId,
    channel_id: ChannelId,
    held: Permissions,
) {
    let grants = grantable(state, user_id, channel_id, held).await;
    push(state, user_id, channel_id, grants).await;
}

/// What a member may do in a call right now, or `None` when they may not be in it at all.
/// For the voice bridge, which stops a bot's sound itself and does not wait for the SFU.
pub(crate) async fn standing(
    state: &AppState,
    user_id: UserId,
    channel_id: ChannelId,
) -> anyhow::Result<Option<Grants>> {
    let held = state
        .store
        .permissions_in_channel(user_id, channel_id)
        .await?;
    if !held.contains(Permissions::VIEW_CHANNEL.union(Permissions::CONNECT)) {
        return Ok(None);
    }
    Ok(Some(grantable(state, user_id, channel_id, held).await))
}

/// What a token for this call would carry: no draw grant on a closed board, no Speak in the AFK room.
async fn grantable(
    state: &AppState,
    user_id: UserId,
    channel_id: ChannelId,
    held: Permissions,
) -> Grants {
    let held = match state.store.channel(channel_id).await {
        Ok(Some(channel)) if !channel.canvas_open() => held.remove(Permissions::USE_CANVAS),
        Ok(_) => held,
        Err(err) => {
            tracing::warn!(%err, "could not read a channel for a voice grant");
            held
        }
    };
    allowed(state, user_id, channel_id, held).await
}

/// The grants `held` allows, less what the AFK channel takes and what a moderator does.
pub(in crate::http) async fn allowed(
    state: &AppState,
    user_id: UserId,
    channel_id: ChannelId,
    held: Permissions,
) -> Grants {
    let held = without_speak_in_afk(state, channel_id, held).await;
    let mut grants = Grants::from_permissions(held);
    match state.store.voice_silence(user_id).await {
        Ok(silence) => {
            grants.publish &= !silence.muted;
            grants.subscribe &= !silence.deafened;
        }
        // Quiet until it can be read: the next heartbeat gives the grant back.
        Err(err) => {
            tracing::warn!(%err, "could not read whether a member is muted in calls");
            grants.publish = false;
        }
    }
    grants
}

/// Nobody speaks in the AFK channel: members sit there muted, whatever their Speak right says.
async fn without_speak_in_afk(
    state: &AppState,
    channel_id: ChannelId,
    held: Permissions,
) -> Permissions {
    match is_afk_channel(state, channel_id).await {
        true => held.remove(Permissions::SPEAK),
        false => held,
    }
}

pub(in crate::http) async fn is_afk_channel(state: &AppState, channel_id: ChannelId) -> bool {
    match state.store.afk_settings().await {
        Ok(settings) => settings.channel_id == Some(channel_id),
        Err(err) => {
            tracing::warn!(%err, "could not read the afk settings for a call");
            false
        }
    }
}

/// Refuses a line or a clip in the AFK channel, where nobody speaks.
pub(in crate::http) async fn refuse_in_afk(
    state: &AppState,
    channel_id: ChannelId,
) -> Result<(), ApiError> {
    let settings = state.store.afk_settings().await?;
    match settings.channel_id == Some(channel_id) {
        true => Err(ApiError::ForbiddenBecause(
            "nobody can speak in the AFK channel",
        )),
        false => Ok(()),
    }
}

/// The code lets an app say who muted them, and not that a right is missing.
const MUTED: ApiError = ApiError::Coded {
    status: StatusCode::FORBIDDEN,
    message: "a moderator muted you in calls",
    code: "voice_muted",
};

/// Refuses a line or a clip from somebody a moderator muted in calls.
pub(in crate::http) async fn refuse_if_muted(
    state: &AppState,
    user_id: UserId,
) -> Result<(), ApiError> {
    match state.store.voice_silence(user_id).await?.muted {
        true => Err(MUTED),
        false => Ok(()),
    }
}

async fn push(state: &AppState, user_id: UserId, channel_id: ChannelId, grants: Grants) {
    match state
        .voice
        .set_participant_grants(channel_id, user_id, grants)
        .await
    {
        Ok(()) | Err(VoiceError::Unavailable) => {}
        Err(VoiceError::Internal(err)) => {
            tracing::warn!(%err, %channel_id, "could not update what a voice participant may publish");
        }
    }
}
