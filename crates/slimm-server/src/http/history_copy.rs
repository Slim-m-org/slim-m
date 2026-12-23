// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whether a channel's older messages are still on their way here, for whoever reads up to the oldest one.

use axum::Router;
use axum::extract::{Path, State};
use axum::routing::get;
use serde::Serialize;

use super::AppState;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json};
use super::messages::parse_uuid;
use crate::ids::ChannelId;
use crate::permissions::Permissions;

pub fn routes() -> Router<AppState> {
    Router::new().route("/channels/{channel_id}/history-copy", get(show))
}

/// Nothing else about the import: members are not told where it comes from.
#[derive(Serialize)]
struct HistoryCopyDto {
    is_copying: bool,
}

async fn show(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
) -> Result<Json<HistoryCopyDto>, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let store = &state.store;
    if !store
        .has_permission(ctx.user_id, channel_id, Permissions::VIEW_CHANNEL)
        .await?
    {
        return Err(ApiError::Forbidden);
    }
    let is_copying = store.is_history_being_copied(channel_id).await?;
    Ok(Json(HistoryCopyDto { is_copying }))
}
