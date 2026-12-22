// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Discord's REST addresses. Each area has its own file with its own `routes`.

use std::time::Duration;

use axum::Router;
use axum::extract::DefaultBodyLimit;
use axum::middleware::{from_fn, from_fn_with_state};
use axum::routing::any;
use slimm_discord::error;
use tower_http::timeout::TimeoutLayer;

use super::Discord;
use super::fault::Fault;
use crate::http::load_limits::{INFLIGHT_WAIT, MAX_INFLIGHT_REQUESTS, cap_inflight};

mod application;
mod bans;
mod caller;
mod channels;
mod commands;
mod followups;
mod gateway_info;
mod guild;
mod interactions;
mod kicks;
mod limits;
mod member_edit;
mod member_roles;
mod members;
mod messages;
mod pins;
mod reactions;
mod role_edit;
mod users;
mod visit;
mod voice_states;

/// Long enough for a slow upload of the largest file.
const TIMEOUT: Duration = Duration::from_secs(600);

fn area() -> Router<Discord> {
    Router::new()
        .merge(application::routes())
        .merge(bans::routes())
        .merge(channels::routes())
        .merge(commands::routes())
        .merge(followups::routes())
        .merge(gateway_info::routes())
        .merge(guild::routes())
        .merge(interactions::routes())
        .merge(kicks::routes())
        .merge(member_edit::routes())
        .merge(member_roles::routes())
        .merge(members::routes())
        .merge(messages::routes())
        .merge(pins::routes())
        .merge(reactions::routes())
        .merge(role_edit::routes())
        .merge(users::routes())
        .merge(voice_states::routes())
        .fallback(any(|| async { Fault::from(error::NOT_FOUND) }))
        .method_not_allowed_fallback(|| async { Fault::from(error::METHOD_NOT_ALLOWED) })
}

/// Older ones than Discord still documents: JDA 4 and discordgo 0.24 ask for 8.
const VERSIONS: [&str; 6] = [
    "/api/v10", "/api/v9", "/api/v8", "/api/v7", "/api/v6", "/api",
];

/// The same routes under every version libraries ask for, and under none.
pub(crate) fn router(discord: &Discord) -> Router {
    let all = VERSIONS
        .into_iter()
        .fold(Router::new(), |all, at| all.nest(at, area()));
    let guarded = all
        .layer(from_fn_with_state(discord.clone(), limits::headers))
        .layer(from_fn(limits::finish))
        .layer(DefaultBodyLimit::disable())
        .layer(TimeoutLayer::with_status_code(
            axum::http::StatusCode::GATEWAY_TIMEOUT,
            TIMEOUT,
        ))
        .with_state(discord.clone());
    let capped = cap_inflight(guarded, MAX_INFLIGHT_REQUESTS, INFLIGHT_WAIT);
    crate::http::guard_panics(capped)
}
