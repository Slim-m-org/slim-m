// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Presence routes: read other users' current status, and set the caller's
//! own visibility preference.
//!
//! Deployment-wide like the member list, not scoped to a channel: presence
//! has never depended on a shared channel, only a shared deployment. Every
//! status returned here goes through [`crate::presence::status_for`], the
//! same function the WebSocket broadcast in [`super::ws`] uses, so a user who
//! chose to appear offline reads as offline through both surfaces or neither.

use axum::Router;
use axum::extract::{DefaultBodyLimit, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::routing::{get, put};
use serde::{Deserialize, Serialize};

use super::AppState;
use super::error::ApiError;
use super::extract::{
    AUTHED_READ, Authed, AuthedLimited, Json, PRESENCE_ACTIVITY, Query, WRITE, enforce,
};
use super::messages::parse_uuid;
use super::new_account::{self, Act};
use super::participant::Participant;
use crate::hub::Event;
use crate::ids::UserId;
use crate::presence::{self, Visibility};
use crate::presence_activity::{Activity, ActivityKind, WireActivities};
use crate::ratelimit::Class;

mod canvas_viewers;
pub(super) mod heartbeat;

const BODY_LIMIT: usize = 1024;

/// Most ids `GET /presence` may be asked about in one request, matching the
/// batch ceiling `GET /users` already uses.
const MAX_BATCH: usize = 100;

/// The presence routes, mounted by [`super::router`].
pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/presence", get(list).patch(set_visibility))
        .route("/presence/canvas-viewers", get(canvas_viewers))
        .route(
            "/presence/activity",
            put(set_activity).delete(clear_activity),
        )
        .route(
            "/presence/heartbeat",
            put(put_heartbeat).delete(delete_heartbeat),
        )
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

// --- Wire types ---

#[derive(Serialize)]
struct PresenceDto {
    user_id: String,
    status: String,
    #[serde(flatten)]
    activities: WireActivities,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    devices: Vec<&'static str>,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    elsewhere: bool,
}

#[derive(Deserialize)]
struct ListPresenceParams {
    ids: Option<String>,
}

#[derive(Deserialize, Serialize)]
struct VisibilityDto {
    visibility: String,
}

// --- Handlers ---

/// Who has each open board the caller can view open, in one read.
async fn canvas_viewers(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
) -> Result<Json<canvas_viewers::CanvasViewersDto>, ApiError> {
    Ok(Json(canvas_viewers::snapshot(&state, ctx.user_id).await?))
}

/// Batch presence lookup. An id with nothing live to report (never existed,
/// or deleted) is simply absent from the result, the same contract
/// [`super::users::list_users`] has for a profile.
async fn list(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    Query(params): Query<ListPresenceParams>,
    State(state): State<AppState>,
) -> Result<Json<Vec<PresenceDto>>, ApiError> {
    let raw = params.ids.unwrap_or_default();
    let mut ids = Vec::new();
    for part in raw.split(',') {
        let part = part.trim();
        if part.is_empty() {
            continue;
        }
        if ids.len() >= MAX_BATCH {
            return Err(ApiError::BadRequest("too many ids requested"));
        }
        ids.push(UserId(parse_uuid(part)?));
    }
    if ids.is_empty() {
        return Err(ApiError::BadRequest("ids is required"));
    }

    // One batched lookup rather than one per id; see `Store::presence_visibility_many`.
    let visibilities = state.store.presence_visibility_many(&ids).await?;
    let tracker = state.hub.presence();
    let mut dtos = Vec::with_capacity(ids.len());
    for target in ids {
        let Some(&visibility) = visibilities.get(&target) else {
            continue;
        };
        let status = presence::status_for(
            ctx.user_id,
            target,
            tracker.effective_visibility(target, visibility),
            tracker.is_connected(target),
            tracker.is_idle(target),
        );
        dtos.push(PresenceDto {
            user_id: target.to_string(),
            status: status.as_str().to_owned(),
            activities: tracker.activities_visible_at(target, status).into(),
            devices: tracker.device_names_visible_at(target, status),
            elsewhere: tracker.is_elsewhere_at(target, status),
        });
    }
    Ok(Json(dtos))
}

/// Sets the caller's durable visibility preference and tells every live
/// viewer at once, rather than waiting for their next reconnect: toggling
/// appear-offline is only a real privacy control if it takes effect
/// immediately.
async fn set_visibility(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    Json(req): Json<VisibilityDto>,
) -> Result<Json<VisibilityDto>, ApiError> {
    let visibility = Visibility::parse(&req.visibility).ok_or(ApiError::BadRequest(
        "visibility must be online, away, dnd, or hidden",
    ))?;

    let _serial = state.hub.presence().lock_visibility_writes().await;
    if !state
        .store
        .set_presence_visibility(ctx.user_id, visibility)
        .await?
    {
        return Err(ApiError::Unauthorized);
    }
    // Refresh the cache before announcing, so the fan-out reads the new choice.
    state.hub.presence().set_visibility(ctx.user_id, visibility);
    state
        .hub
        .canvas_viewers()
        .mark_user_dirty(ctx.user_id, crate::store::now_ms());
    state.hub.publish(Event::visibility_switched(ctx.user_id));

    Ok(Json(VisibilityDto {
        visibility: visibility.as_str().to_owned(),
    }))
}

/// Sets what the caller is doing. Held in memory against their live socket
/// or heartbeat; a caller with neither is accepted and simply forgotten.
async fn set_activity(
    Participant(ctx): Participant<PRESENCE_ACTIVITY>,
    State(state): State<AppState>,
    Json(activity): Json<Activity>,
) -> Result<StatusCode, ApiError> {
    activity
        .validate_from_client()
        .map_err(ApiError::BadRequest)?;
    let said = [Some(activity.title.as_str()), activity.subtitle.as_deref()];
    let said: Vec<&str> = said.into_iter().flatten().collect();
    new_account::ask(&state, ctx.user_id, Act::Show(&said)).await?;
    let changed = state
        .hub
        .presence()
        .set_client_activity(ctx.user_id, activity);
    announce(&state, ctx.user_id, changed);
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
struct ClearActivityParams {
    #[serde(rename = "type")]
    kind: Option<ActivityKind>,
}

/// Clears what the caller set: one kind, or both with none named. Idempotent;
/// the Steam activity stays.
async fn clear_activity(
    Authed(ctx): Authed,
    parts: Parts,
    Query(params): Query<ClearActivityParams>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::PresenceActivity)?;
    let changed = state
        .hub
        .presence()
        .clear_client_activity(ctx.user_id, params.kind);
    announce(&state, ctx.user_id, changed);
    Ok(StatusCode::NO_CONTENT)
}

/// Keeps the caller present without a socket; see [`heartbeat`].
async fn put_heartbeat(
    Participant(ctx): Participant<PRESENCE_ACTIVITY>,
    State(state): State<AppState>,
    Json(req): Json<heartbeat::HeartbeatRequest>,
) -> Result<Json<heartbeat::HeartbeatDto>, ApiError> {
    Ok(Json(heartbeat::record(
        &state,
        ctx.user_id,
        ctx.session_id,
        req,
    )?))
}

/// Ends the caller's heartbeat. Idempotent.
async fn delete_heartbeat(
    Authed(ctx): Authed,
    parts: Parts,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::PresenceActivity)?;
    heartbeat::end(&state, ctx.user_id);
    Ok(StatusCode::NO_CONTENT)
}

/// Fans out through [`Event::PresenceChanged`], so each viewer's frame is
/// resolved by the same rule as their status; a hidden user's changes reach only their own sockets.
fn announce(state: &AppState, user_id: UserId, changed: bool) {
    if changed {
        state.hub.publish(Event::presence_changed(user_id));
    }
}
