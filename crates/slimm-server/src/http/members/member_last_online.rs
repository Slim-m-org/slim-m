// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `GET /members/last-online`: when each member was last connected, for an admin deciding who has
//! gone quiet.
//!
//! Gated on MANAGE_SERVER and charged [`Class::Write`] like `/members/activity`. It is the
//! account's real last connection: hidden presence hides a member from other members, not from the
//! admin deciding whether an account is in use, which a hidden-but-active member must not fail.

use axum::Router;
use axum::extract::{DefaultBodyLimit, State};
use axum::http::request::Parts;
use axum::routing::get;
use serde::Serialize;

use super::super::AppState;
use super::super::error::ApiError;
use super::super::extract::{Authed, Json, enforce, require_manage_server};
use crate::ratelimit::Class;
use crate::store::now_ms;

const BODY_LIMIT: usize = 256;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/members/last-online", get(list_last_online))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Serialize)]
struct LastOnlineDto {
    user_id: String,
    /// Unix milliseconds; the present moment for a member connected now, `null` for one never seen.
    last_online_at: Option<i64>,
}

async fn list_last_online(
    Authed(ctx): Authed,
    parts: Parts,
    State(state): State<AppState>,
) -> Result<Json<Vec<LastOnlineDto>>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    require_manage_server(&state, ctx.user_id).await?;
    let now = now_ms();
    let presence = state.hub.presence();
    let all = state.store.last_online_all().await?;
    Ok(Json(
        all.into_iter()
            .map(|(user_id, seen)| LastOnlineDto {
                user_id: user_id.to_string(),
                last_online_at: if presence.is_connected(user_id) {
                    Some(now)
                } else {
                    seen
                },
            })
            .collect(),
    ))
}
