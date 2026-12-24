// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The admin's limit on the Space's custom emoji: `GET`/`PATCH /space/emoji-limit`.
//!
//! It writes its own audit row, to say what the limit was before.

use axum::Router;
use axum::extract::{DefaultBodyLimit, State};
use axum::http::request::Parts;
use axum::routing::get;
use serde::{Deserialize, Serialize};

use super::AppState;
use super::error::ApiError;
use super::extract::{Authed, AuthedLimited, Json, WRITE, enforce, require_manage_server};
use super::post_commit::after_commit;
use crate::hub::Event;
use crate::ratelimit::Class;

const BODY_LIMIT: usize = 256;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/space/emoji-limit", get(read_limit).patch(update_limit))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Serialize, Deserialize)]
struct EmojiLimitDto {
    /// Most custom emoji the Space may hold before adding is refused, 0 for no limit.
    limit: i64,
}

async fn read_limit(
    State(state): State<AppState>,
    parts: Parts,
    Authed(ctx): Authed,
) -> Result<Json<EmojiLimitDto>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::AuthedRead)?;
    require_manage_server(&state, ctx.user_id).await?;
    Ok(Json(EmojiLimitDto {
        limit: state.store.custom_emoji_limit().await?,
    }))
}

async fn update_limit(
    State(state): State<AppState>,
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Json(body): Json<EmojiLimitDto>,
) -> Result<Json<EmojiLimitDto>, ApiError> {
    require_manage_server(&state, ctx.user_id).await?;
    if body.limit < 0 {
        return Err(ApiError::BadRequest("limit must not be negative"));
    }
    let previous = state.store.set_custom_emoji_limit(body.limit).await?;
    if previous != body.limit {
        state.hub.publish(Event::SpaceSettingsChanged);
        let detail = serde_json::json!({ "from": previous, "to": body.limit }).to_string();
        let row = state
            .store
            .record_admin_change(ctx.user_id, "space.emoji_limit", None, &detail);
        after_commit("its audit row", row.await);
    }
    Ok(Json(body))
}
