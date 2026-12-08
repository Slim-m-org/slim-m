// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `POST /channels/{id}/voice/speaking`: a call member's report that they are talking, which is
//! what the AFK timeout counts silence against. Only clients know who is speaking.

use axum::extract::{Path, State};
use axum::http::StatusCode;
use serde::Deserialize;

use super::super::AppState;
use super::super::error::ApiError;
use super::super::extract::{AuthedLimited, Json, WRITE};
use super::super::messages::parse_uuid;
use crate::ids::ChannelId;

#[derive(Deserialize)]
pub(super) struct SpeakingRequest {
    speaking: bool,
}

/// A quiet report starts tracking, so a client says it will report speech; a speaking one resets the clock.
/// A caller with no call on record is ignored, so a bystander cannot track or reset anyone.
pub(super) async fn report_speaking(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
    Json(body): Json<SpeakingRequest>,
) -> Result<StatusCode, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    super::voice_self_state::may_report(&state, &ctx, channel_id).await?;
    if state.voice.has_heartbeat(ctx.user_id, channel_id) {
        state
            .voice
            .afk()
            .report(ctx.user_id, channel_id, body.speaking);
    }
    Ok(StatusCode::NO_CONTENT)
}
