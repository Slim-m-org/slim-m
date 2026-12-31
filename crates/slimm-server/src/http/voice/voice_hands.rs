// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Raising a hand in a call, and lowering one's own or, for whoever may mute others, anybody's
//! (decision 0173). Kept by the SFU for as long as its owner is in the room and never stored.

use std::time::Duration;

use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use futures_util::{StreamExt, stream};
use serde::Deserialize;

use super::super::AppState;
use super::super::error::ApiError;
use super::super::extract::{AuthedLimited, Json, WRITE, enforce};
use super::super::messages::parse_uuid;
use super::super::participant::require_not_timed_out;
use super::voice_access::on_a_call;
use super::voice_self_state::may_report;
use crate::arrange::Arrange as _;
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::store::{DM_CHANNEL_KIND, SessionContext};
use crate::voice::VoiceError;

/// How many calls have their hands lowered at once after the switch goes off.
const LOWER_CONCURRENCY: usize = 8;

/// How long the admin's request waits for that; an SFU that hangs is worked through after the answer.
const LOWER_WAIT: Duration = Duration::from_secs(2);

/// How long after a refusal the second try at a call's hands comes.
const LOWER_AGAIN_AFTER: Duration = Duration::from_millis(500);

#[derive(Deserialize)]
pub(super) struct HandRequest {
    raised: bool,
}

const NOT_IN_CALL: ApiError = ApiError::Coded {
    status: StatusCode::CONFLICT,
    message: "join the call to raise a hand",
    code: "not_in_call",
};
const SWITCHED_OFF: ApiError = ApiError::Coded {
    status: StatusCode::FORBIDDEN,
    message: "raised hands are switched off in this Space",
    code: "raised_hands_off",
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
    refuse_if_switched_off(state).await?;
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
    raised.map_err(unreachable_room)?;
    // Switched off while this one went up, so the pass that lowers every hand may have missed it.
    let still_on = refuse_if_switched_off(state).await;
    if still_on.is_err() {
        let lowered = state.voice.lower_hand(channel_id, ctx.user_id).await;
        lowered.map_err(unreachable_room)?;
    }
    still_on
}

async fn refuse_if_switched_off(state: &AppState) -> Result<(), ApiError> {
    if state.store.raised_hands_enabled().await? {
        return Ok(());
    }
    Err(SWITCHED_OFF)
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
    let lowered = lowered.map_err(unreachable_room)?;
    if lowered.any {
        tell(&state, channel_id);
    }
    match lowered.refused {
        Some(err) => Err(unreachable_room(err)),
        None => Ok(StatusCode::NO_CONTENT),
    }
}

/// Lowers every hand in every running call, for a Space that just switched them off. One call the
/// SFU refuses is logged and holds up neither the others nor the setting.
///
/// A task of its own, so that neither an admin's app going away halfway nor an SFU slower than
/// [`LOWER_WAIT`] leaves a hand up.
pub(in crate::http) async fn lower_everywhere(state: &AppState) {
    let mut channels: Vec<_> = on_a_call(state)
        .into_iter()
        .map(|(_, channel_id)| channel_id)
        .collect();
    channels.arrange_by_key(|channel| channel.0);
    channels.dedup();
    let state = state.clone();
    let lowering = crate::sleep::work::spawn("calls", async move {
        stream::iter(channels)
            .for_each_concurrent(LOWER_CONCURRENCY, |channel_id| {
                lower_switched_off(&state, channel_id)
            })
            .await;
    });
    match tokio::time::timeout(LOWER_WAIT, lowering).await {
        Ok(Ok(())) => {}
        Ok(Err(err)) => {
            tracing::warn!(%err, "could not lower the hands of a Space that switched them off");
        }
        Err(_) => tracing::warn!("hands that were switched off are still being lowered"),
    }
}

/// Lowers what is up in a call somebody just joined while hands are off: after a restart the
/// server knows a call only from its first beat, so [`lower_everywhere`] may have missed it.
pub(super) async fn lower_missed(state: &AppState, channel_id: ChannelId) {
    match state.store.raised_hands_enabled().await {
        Ok(true) => {}
        Ok(false) => lower_switched_off(state, channel_id).await,
        Err(err) => tracing::warn!(%err, "could not read whether raised hands are switched off"),
    }
}

/// Tries twice, because nobody can repeat this the way they press "Lower all" again.
async fn lower_switched_off(state: &AppState, channel_id: ChannelId) {
    for wait in [None, Some(LOWER_AGAIN_AFTER)] {
        if let Some(wait) = wait {
            tokio::time::sleep(wait).await;
        }
        let refused = match state.voice.lower_all_hands(channel_id).await {
            Ok(lowered) => {
                if lowered.any {
                    tell(state, channel_id);
                }
                lowered.refused
            }
            Err(err) => Some(err),
        };
        match refused {
            None | Some(VoiceError::Unavailable) => return,
            Some(VoiceError::Internal(err)) => {
                tracing::warn!(%err, %channel_id, "could not lower a call's hands as they were switched off");
            }
        }
    }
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
