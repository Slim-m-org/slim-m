// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the host asks for the owner of this Space once it knows that it is them: a new password,
//! and turning their second step off. Never for anybody else
//! (docs/discord-compat/hosted-move.md).

use axum::Router;
use axum::extract::{DefaultBodyLimit, State};
use axum::http::StatusCode;
use axum::routing::post;
use serde::{Deserialize, Serialize};

use super::AppState;
use super::error::ApiError;
use super::extract::Json;
use super::host_key::HostOnLine;
use super::messages::parse_uuid;
use super::space_owner::{settled_owner, turn_to_judge};
use crate::hub::Event;
use crate::ids::UserId;
use crate::store::{OwnerReset, Turn};

const BODY_LIMIT: usize = 1024;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/hosted/owner-reset", post(reset))
        .route("/hosted/second-step-off", post(second_step_off))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Deserialize)]
struct OwnerBody {
    /// Who the host knows as the owner, by their id here.
    owner: String,
}

#[derive(Serialize)]
#[serde(tag = "state", rename_all = "snake_case")]
enum ResetDto {
    Code {
        code: String,
        expires_at: i64,
        username: String,
    },
    Waits {
        open_at: i64,
    },
    Stopped {
        until: i64,
    },
    NotOwner,
}

/// The turn to write, if `body` names the owner of this moment.
async fn turn_about(
    state: &AppState,
    body: &OwnerBody,
) -> Result<Option<(UserId, Turn)>, ApiError> {
    let owner = UserId(parse_uuid(&body.owner)?);
    let (judging, turn) = turn_to_judge(state).await?;
    let is_owner = settled_owner(&judging).await? == Some(owner);
    Ok(is_owner.then_some((owner, turn)))
}

async fn reset(
    _: HostOnLine,
    State(state): State<AppState>,
    Json(body): Json<OwnerBody>,
) -> Result<Json<ResetDto>, ApiError> {
    let Some((owner, turn)) = turn_about(&state, &body).await? else {
        return Ok(Json(ResetDto::NotOwner));
    };
    Ok(Json(match state.store.reset_owner(turn, owner).await? {
        OwnerReset::Code { code, expires_at } => {
            let profile = state.store.user_profile(owner).await?;
            ResetDto::Code {
                code,
                expires_at,
                username: profile.map(|it| it.username).unwrap_or_default(),
            }
        }
        OwnerReset::Waits { open_from, is_new } => {
            if is_new {
                state.hub.publish(Event::HostChanged { user_id: owner });
            }
            ResetDto::Waits { open_at: open_from }
        }
        OwnerReset::Stopped { until } => ResetDto::Stopped { until },
    }))
}

async fn second_step_off(
    _: HostOnLine,
    State(state): State<AppState>,
    Json(body): Json<OwnerBody>,
) -> Result<StatusCode, ApiError> {
    let about = turn_about(&state, &body).await?;
    let (owner, turn) = about.ok_or(ApiError::Conflict("they do not own this Space"))?;
    if state.store.end_second_step_of_owner(turn, owner).await? {
        state.hub.publish(Event::HostChanged { user_id: owner });
    }
    Ok(StatusCode::NO_CONTENT)
}
