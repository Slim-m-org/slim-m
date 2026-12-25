// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `GET`/`PATCH /space/afk`: the admin's AFK timeout, what happens when it runs out, and the
//! voice channel a move goes to. The sweep in [`crate::sweeps`] enforces it.

use axum::Router;
use axum::extract::{DefaultBodyLimit, State};
use axum::http::request::Parts;
use axum::routing::get;
use serde::{Deserialize, Serialize};

use super::AppState;
use super::error::ApiError;
use super::extract::{Authed, AuthedLimited, Json, WRITE, enforce, require_manage_server};
use super::messages::parse_uuid;
use crate::hub::Event;
use crate::ids::ChannelId;
use crate::ratelimit::Class;
use crate::store::{AfkAction, AfkSettings, VOICE_CHANNEL_KIND, afk_timeout_in_range};

const BODY_LIMIT: usize = 512;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/space/afk", get(read).patch(update))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Serialize, Deserialize)]
struct AfkDto {
    /// Minutes in a call without speaking before the action; 0 is off.
    timeout_minutes: i64,
    /// `disconnect` or `move`.
    action: String,
    /// The voice channel a move goes to, or `null` for none.
    channel_id: Option<String>,
}

impl From<AfkSettings> for AfkDto {
    fn from(settings: AfkSettings) -> Self {
        Self {
            timeout_minutes: settings.timeout_minutes,
            action: settings.action.as_str().to_owned(),
            channel_id: settings.channel_id.map(|id| id.to_string()),
        }
    }
}

async fn read(
    State(state): State<AppState>,
    parts: Parts,
    Authed(ctx): Authed,
) -> Result<Json<AfkDto>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::AuthedRead)?;
    require_manage_server(&state, ctx.user_id).await?;
    Ok(Json(state.store.afk_settings().await?.into()))
}

/// A timeout out of range, an unknown action or a channel that is not a voice channel is refused.
async fn update(
    State(state): State<AppState>,
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Json(body): Json<AfkDto>,
) -> Result<Json<AfkDto>, ApiError> {
    require_manage_server(&state, ctx.user_id).await?;
    if !afk_timeout_in_range(body.timeout_minutes) {
        return Err(ApiError::BadRequest("timeout_minutes out of range"));
    }
    let action = AfkAction::parse(&body.action)
        .ok_or(ApiError::BadRequest("action must be disconnect or move"))?;
    let channel_id = match body.channel_id.as_deref() {
        None => None,
        Some(raw) => {
            let id = ChannelId(parse_uuid(raw)?);
            let channel = state.store.channel(id).await?;
            if !channel
                .is_some_and(|c| c.kind == VOICE_CHANNEL_KIND && c.parent_message_id.is_none())
            {
                return Err(ApiError::BadRequest("channel_id must be a voice channel"));
            }
            Some(id)
        }
    };
    let settings = AfkSettings {
        timeout_minutes: body.timeout_minutes,
        action,
        channel_id,
    };
    state.store.set_afk_settings(settings).await?;
    state.hub.publish(Event::SpaceSettingsChanged);
    // The voice access watch wakes on permission events only, so people already on a call are pushed here.
    let state = state.clone();
    crate::sleep::work::spawn("calls", async move {
        super::voice::voice_access::evict_who_lost_access(&state).await
    });
    Ok(Json(settings.into()))
}
