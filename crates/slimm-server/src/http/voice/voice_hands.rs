// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Raising a hand in a call, and lowering one's own or, for whoever may mute others, anybody's
//! (decision 0173). Kept by the SFU for as long as its owner is in the room and never stored.

use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use serde::Deserialize;

use super::super::AppState;
use super::super::error::ApiError;
use super::super::extract::{AuthedLimited, Json, WRITE, enforce};
use super::super::messages::parse_uuid;
use super::super::participant::require_not_timed_out;
use super::voice_self_state::may_report;
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::store::{DM_CHANNEL_KIND, SessionContext};
use crate::voice::VoiceError;

#[derive(Deserialize)]
pub(super) struct HandRequest {
    raised: bool,
}

const NOT_IN_CALL: ApiError = ApiError::Coded {
    status: StatusCode::CONFLICT,
    message: "join the call to raise a hand",
    code: "not_in_call",
};

/// Raises or lowers the caller's hand. Raising it again keeps its place, which is also how an app
/// takes the place back after its connection dropped.
pub(super) async fn set_own(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    parts: Parts,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
    Json(body): Json<HandRequest>,
) -> Result<StatusCode, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    may_report(&state, &ctx, channel_id).await?;
    // Only a raise reaches everybody with a notice, and a hand must always go down.
    if body.raised {
        enforce(&state, &parts, Some(&ctx), Class::RaisedHand)?;
        require_not_timed_out(&state, ctx.user_id).await?;
        raise(&state, &ctx, channel_id).await?;
        tell(&state, channel_id);
    } else {
        let lowered = state.voice.lower_hand(channel_id, ctx.user_id).await;
        tell_if(&state, channel_id, lowered)?;
    }
    Ok(StatusCode::NO_CONTENT)
}

async fn raise(
    state: &AppState,
    ctx: &SessionContext,
    channel_id: ChannelId,
) -> Result<(), ApiError> {
    super::voice_grants::refuse_in_afk(state, channel_id).await?;
    refuse_between_two(state, channel_id).await?;
    let present = state.voice.list_participants(channel_id).await;
    let present = present.map_err(unreachable_room)?;
    let me = present
        .iter()
        .find(|p| p.user_id == ctx.user_id)
        .ok_or(NOT_IN_CALL)?;
    let raised = state
        .voice
        .raise_hand(channel_id, ctx.user_id, me.hand_raised_at)
        .await;
    raised.map_err(unreachable_room)
}

async fn refuse_between_two(state: &AppState, channel_id: ChannelId) -> Result<(), ApiError> {
    let channel = super::callable_channel(state, channel_id).await?;
    if channel.kind == DM_CHANNEL_KIND && state.store.group_dm_members(channel_id).await?.is_empty()
    {
        return Err(ApiError::Conflict(
            "a call between two people has no raised hands",
        ));
    }
    Ok(())
}

/// Lowers one member's hand.
pub(super) async fn lower(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path((channel_id, user_id)): Path<(String, String)>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let target = UserId(parse_uuid(&user_id)?);
    may_lower(&state, &ctx, channel_id).await?;
    let lowered = state.voice.lower_hand(channel_id, target).await;
    tell_if(&state, channel_id, lowered)?;
    Ok(StatusCode::NO_CONTENT)
}

/// Lowers every hand in the call.
pub(super) async fn lower_all(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    may_lower(&state, &ctx, channel_id).await?;
    let lowered = state.voice.lower_all_hands(channel_id).await;
    tell_if(&state, channel_id, lowered)?;
    Ok(StatusCode::NO_CONTENT)
}

/// The right that mutes others. Rank does not count: a lowered hand takes nothing from anybody.
async fn may_lower(
    state: &AppState,
    ctx: &SessionContext,
    channel_id: ChannelId,
) -> Result<(), ApiError> {
    let needed = Permissions::VIEW_CHANNEL.union(Permissions::KICK_MEMBERS);
    super::super::write_refusal::require(state, ctx.user_id, channel_id, needed).await?;
    super::callable_channel(state, channel_id).await?;
    Ok(())
}

/// Has everyone who sees the channel read who is in the call, and whose hand is up, again.
fn tell(state: &AppState, channel_id: ChannelId) {
    state.voice.roster_cache().invalidate(channel_id);
    state.hub.nudge_voice_roster(channel_id);
}

/// Only a hand that was up is news, so nobody outside the call can make a channel read again.
fn tell_if(
    state: &AppState,
    channel_id: ChannelId,
    lowered: Result<bool, VoiceError>,
) -> Result<(), ApiError> {
    if lowered.map_err(unreachable_room)? {
        tell(state, channel_id);
    }
    Ok(())
}

fn unreachable_room(err: VoiceError) -> ApiError {
    match err {
        VoiceError::Unavailable => ApiError::NotConfigured("this server has no voice configured"),
        VoiceError::Internal(err) => {
            tracing::warn!(%err, "could not change a raised hand");
            ApiError::Unavailable
        }
    }
}
