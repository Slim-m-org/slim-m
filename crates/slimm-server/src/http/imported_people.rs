// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Finding somebody who was copied from Discord. The member list leaves them out, because nobody
//! is behind them, but a search for what they wrote needs their name.

use axum::Router;
use axum::extract::{Query, State};
use axum::routing::get;
use serde::Deserialize;

use super::AppState;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json};
use super::users::{UserDto, to_dtos};
use crate::arrange::Arrange as _;
use crate::discord::import::Search;

const LIMIT: usize = 20;
const LIMIT_MAX: usize = 50;
/// Longer than any name.
const QUERY_MAX: usize = 100;

pub fn routes() -> Router<AppState> {
    Router::new().route("/imported-people", get(find))
}

#[derive(Deserialize)]
struct FindParams {
    #[serde(default)]
    q: String,
    limit: Option<usize>,
    /// Leaves out bots and whoever is banned, whom no claim code can be made for.
    #[serde(default)]
    people_only: bool,
}

async fn find(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    Query(params): Query<FindParams>,
    State(state): State<AppState>,
) -> Result<Json<Vec<UserDto>>, ApiError> {
    let limit = params.limit.unwrap_or(LIMIT);
    if !(1..=LIMIT_MAX).contains(&limit) {
        return Err(ApiError::BadRequest("limit must be between 1 and 50"));
    }
    let text = params.q.trim();
    if text.chars().count() > QUERY_MAX {
        return Err(ApiError::BadRequest("q must be at most 100 characters"));
    }
    let wanted = Search {
        text,
        people_only: params.people_only,
        limit,
    };
    let store = &state.store;
    let found = state
        .discord_imports
        .find_people(store, ctx.user_id, wanted)
        .await?;
    // The order of the names, which reading the profiles does not keep.
    let mut users = store.user_profiles(&found).await?;
    users.arrange_by_key(|user| found.iter().position(|id| *id == user.id));
    Ok(Json(to_dtos(store, users).await?))
}
