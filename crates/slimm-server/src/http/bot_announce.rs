// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Telling a bot written for Discord once more that it was added to the Space.
//!
//! A bot is in the Space from the moment it is made, before it first connects. So it never sees
//! the server arrive while it runs, and some set a server up only then. Nothing changes in the
//! Space; the bot is told that it left and is back.

use axum::Router;
use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::routing::post;

use super::AppState;
use super::error::ApiError;
use super::extract::{AuthedLimited, WRITE, require_human, require_manage_server};
use super::messages::parse_uuid;
use crate::hub::AWAY;
use crate::ids::UserId;
use crate::ratelimit::Class;

pub fn routes() -> Router<AppState> {
    Router::new().route("/bots/{bot_id}/announce", post(announce))
}

async fn announce(
    State(state): State<AppState>,
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(bot_id): Path<String>,
) -> Result<StatusCode, ApiError> {
    require_manage_server(&state, ctx.user_id).await?;
    require_human(&state, ctx.user_id).await?;
    let bot_id = UserId(parse_uuid(&bot_id)?);
    if !state.store.is_bot_account(bot_id).await? {
        return Err(ApiError::NotFound("no such bot"));
    }
    let bots = state.hub.listening_bots();
    // A session outlives its connection by a little, and then nobody would be told.
    let hears = state.hub.presence().is_connected(bot_id) && bots.hears(bot_id, false);
    let not_connected = ApiError::Coded {
        status: StatusCode::CONFLICT,
        message: "the bot is not connected",
        code: "bot_not_connected",
    };
    if !hears {
        return Err(not_connected);
    }
    let under_way = ApiError::RateLimited {
        retry_after_seconds: AWAY.as_secs(),
    };
    if bots.is_announcing(bot_id) {
        return Err(under_way);
    }
    let key = format!("b:{bot_id}");
    state.limiter.admit(Class::BotAnnounce, &key)?;
    match bots.announce(bot_id) {
        true => Ok(StatusCode::NO_CONTENT),
        // Somebody else pressed in the same moment.
        false if bots.is_announcing(bot_id) => Err(under_way),
        false => Err(not_connected),
    }
}
