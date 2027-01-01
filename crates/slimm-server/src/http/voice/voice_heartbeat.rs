// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `POST /channels/{id}/voice/heartbeat`: proof that the caller is still on the call.

use axum::Json;
use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::response::{IntoResponse, Response};
use serde::Deserialize;

use super::super::AppState;
use super::super::error::ApiError;
use super::super::extract::{Authed, Query, enforce};
use super::super::messages::parse_uuid;
use super::{
    voice_access, voice_hands, voice_held, voice_join_gates, voice_keys, voice_one_call, voice_ring,
};
use crate::hub::Event;
use crate::ids::ChannelId;
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::voice::CallRingOutcome;

#[derive(Deserialize)]
pub(super) struct HeartbeatParams {
    /// The caller's card in an encrypted call, to be answered with what is new there.
    pub(super) card_id: Option<String>,
}

/// Refreshes proof that the caller is still on this channel's call, gated on
/// `CONNECT`. A first heartbeat is a join: it publishes the activity change
/// and answers a ring naming the caller, claiming the ring before recording
/// the heartbeat so the timeout sweep cannot also take it.
pub(super) async fn beat(
    Authed(ctx): Authed,
    parts: Parts,
    Path(channel_id): Path<String>,
    Query(params): Query<HeartbeatParams>,
    State(state): State<AppState>,
) -> Result<Response, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    let channel_id = ChannelId(parse_uuid(&channel_id)?);

    if !state.voice.is_enabled() {
        return Err(ApiError::NotConfigured(
            "this server has no voice configured",
        ));
    }

    let permissions = voice_held::to_stay(&state, ctx.user_id, channel_id).await?;
    let needed = Permissions::VIEW_CHANNEL.union(Permissions::CONNECT);
    if !permissions.contains(needed) {
        // Still beating means still in the room, whatever change took the access away.
        voice_access::cut_off(&state, ctx.user_id, channel_id).await;
        return Err(ApiError::Forbidden);
    }
    let channel = super::callable_channel(&state, channel_id).await?;

    // Only a first join answers; see this function's own doc for both halves of why.
    let answered = if state.voice.has_heartbeat(ctx.user_id, channel_id) {
        None
    } else {
        voice_join_gates::check_first_heartbeat(&state, &channel, ctx.user_id).await?;
        state.voice.rings().answer(channel_id, ctx.user_id)
    };

    state.voice.move_permits().beat(ctx.user_id, channel_id);
    let is_a_real_join = state
        .voice
        .record_heartbeat_reporting_new(ctx.user_id, channel_id);
    if is_a_real_join {
        // A rejoin starts the silence clock over; the leave left the old one for the sweep to find.
        state
            .voice
            .afk()
            .touch_at(ctx.user_id, channel_id, std::time::Instant::now());
        // A report sent before this first beat could not nudge, so the cached read may predate it.
        state.voice.roster_cache().invalidate(channel_id);
        state
            .hub
            .publish(Event::VoiceActivityChanged { channel_id });
        let (state, user_id) = (state.clone(), ctx.user_id);
        crate::sleep::work::spawn("calls", async move {
            // The join webhook asks this too, but one can be lost and some deployments have none.
            voice_one_call::end_unchosen(&state, user_id, channel_id).await;
            crate::reopen_deferred(&state.store, &state.voice, channel_id).await;
            voice_hands::lower_missed(&state, channel_id).await;
        });
    }
    voice_ring::announce_if_pending(&state, channel_id, ctx.user_id);
    if let Some((ring_id, caller_id)) = answered {
        state.hub.publish(Event::CallRingEnded {
            channel_id,
            ring_id,
            outcome: CallRingOutcome::Answered,
        });
        voice_ring::record_call(
            &state,
            channel_id,
            ring_id,
            caller_id,
            CallRingOutcome::Answered,
        )
        .await;
    }
    match params.card_id {
        Some(card) => {
            let pulse = voice_keys::pulse(&state, channel_id, ctx.user_id, &card)?;
            Ok(Json(pulse).into_response())
        }
        None => Ok(StatusCode::NO_CONTENT.into_response()),
    }
}
