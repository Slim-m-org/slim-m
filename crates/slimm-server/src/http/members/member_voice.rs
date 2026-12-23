// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `PUT /members/{user_id}/voice-silence`: muting or deafening somebody in every call.
//!
//! KICK_MEMBERS, like a timeout: both take somebody's voice away. What they may publish and
//! hear is the SFU's to enforce, so a call in progress changes at once; see
//! [`super::super::voice::voice_grants`].

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::middleware::from_fn;
use axum::routing::put;
use serde::Deserialize;

use super::super::AppState;
use super::super::error::ApiError;
use super::super::extract::{AuthedLimited, Json, WRITE};
use super::super::messages::parse_uuid;
use super::super::post_commit::run_to_completion;
use super::super::safety::validate_reason;
use super::super::space_owner::turn_to_judge;
use super::{BODY_LIMIT, authorize};
use crate::hub::Event;
use crate::ids::UserId;
use crate::permissions::Permissions;
use crate::store::VoiceSilence;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route(
            "/members/{user_id}/voice-silence",
            put(set).layer(from_fn(run_to_completion)),
        )
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Deserialize)]
struct SilenceRequest {
    muted: bool,
    deafened: bool,
    reason: Option<String>,
}

async fn set(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(user_id): Path<String>,
    State(state): State<AppState>,
    Json(req): Json<SilenceRequest>,
) -> Result<StatusCode, ApiError> {
    let target = UserId(parse_uuid(&user_id)?);
    may_silence(&state, ctx.user_id, target).await?;
    let reason = validate_reason(req.reason.as_deref(), false)?;
    let silence = VoiceSilence {
        muted: req.muted,
        deafened: req.deafened,
    };
    let (judge, turn) = turn_to_judge(&state).await?;
    may_silence(&judge, ctx.user_id, target).await?;
    let changed = judge
        .store
        .set_voice_silence(turn, target, silence, (ctx.user_id, reason.as_deref()))
        .await?;
    if silence.muted {
        state.tts.forget(target);
    }
    if changed {
        state.hub.publish(Event::VoiceSilenceChanged {
            user_id: target,
            muted: silence.muted,
            deafened: silence.deafened,
        });
    }
    Ok(StatusCode::NO_CONTENT)
}

async fn may_silence(state: &AppState, caller: UserId, target: UserId) -> Result<(), ApiError> {
    authorize(state, caller, target, Permissions::KICK_MEMBERS).await?;
    match state.store.user_profile(target).await? {
        Some(_) => Ok(()),
        None => Err(ApiError::NotFound("no such member")),
    }
}
