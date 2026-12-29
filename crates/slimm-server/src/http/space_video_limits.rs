// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `GET`/`PATCH /space/video-limits`: the admin's codec preference and bitrate cap.
//! Members read the effective values from `GET /version`, since every sender applies them.

use axum::Router;
use axum::extract::{DefaultBodyLimit, State};
use axum::http::request::Parts;
use axum::routing::get;
use serde::{Deserialize, Serialize};

use super::AppState;
use super::error::ApiError;
use super::extract::{Authed, AuthedLimited, Json, WRITE, enforce, require_manage_server};
use crate::hub::Event;
use crate::ratelimit::Class;
use crate::store::{VideoCodecPreference, VideoLimits, bitrate_in_range};

const BODY_LIMIT: usize = 256;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/space/video-limits", get(read).patch(update))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Serialize, Deserialize)]
struct VideoLimitsDto {
    /// `auto`, `software` or `h264`.
    codec: String,
    /// The most a video track may publish at, in kbps; 0 leaves it automatic.
    max_bitrate_kbps: i64,
}

impl From<VideoLimits> for VideoLimitsDto {
    fn from(limits: VideoLimits) -> Self {
        Self {
            codec: limits.codec.as_str().to_owned(),
            max_bitrate_kbps: limits.max_bitrate_kbps,
        }
    }
}

async fn read(
    State(state): State<AppState>,
    parts: Parts,
    Authed(ctx): Authed,
) -> Result<Json<VideoLimitsDto>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::AuthedRead)?;
    require_manage_server(&state, ctx.user_id).await?;
    Ok(Json(state.store.video_limits().await?.into()))
}

/// A value outside the settable range is refused rather than clamped.
async fn update(
    State(state): State<AppState>,
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Json(body): Json<VideoLimitsDto>,
) -> Result<Json<VideoLimitsDto>, ApiError> {
    require_manage_server(&state, ctx.user_id).await?;
    let codec = VideoCodecPreference::parse(&body.codec)
        .ok_or(ApiError::BadRequest("codec must be auto, software or h264"))?;
    if !bitrate_in_range(body.max_bitrate_kbps) {
        return Err(ApiError::BadRequest("max_bitrate_kbps out of range"));
    }
    let limits = VideoLimits {
        codec,
        max_bitrate_kbps: body.max_bitrate_kbps,
    };
    state.store.set_video_limits(limits).await?;
    state.hub.publish(Event::SpaceSettingsChanged);
    Ok(Json(limits.into()))
}
