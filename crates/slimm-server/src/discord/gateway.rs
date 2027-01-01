// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The live connection, as Discord's libraries expect it at `/gateway`.
//!
//! - [`socket`] speaks the protocol: hello, identify, heartbeats, resume.
//! - [`session`] outlives a socket by a little: it follows this server's events and keeps
//!   the last ones for a bot that comes back.
//! - [`line`] keeps a session's last frames, [`ledger`] counts what they hold, and
//!   [`registry`] knows the sessions. [`leftovers`] are the commands one could not deliver.
//! - [`events`] turns a native event, once the native filter let it through, into Discord's.
//! - [`encoding`] writes and reads frames as JSON or as Erlang terms, and [`packing`] compresses
//!   them, both the way a library asked for.

use axum::Router;
use axum::extract::{Query, State, WebSocketUpgrade};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use serde::Deserialize;

use super::Discord;
use super::origin::Origin;
use crate::http::ws::bridge;
use crate::ratelimit::Class;
use crate::serve::MaybeStopping;

mod audit_feed;
mod encoding;
mod events;
mod ledger;
mod leftovers;
mod line;
mod members;
mod packing;
mod presence;
mod ready;
mod registry;
mod session;
mod shared;
mod socket;
mod waiting;

pub(crate) use registry::{STARTS_A_DAY, STARTS_AT_ONCE, Sessions};

/// Room for the largest member request, which names a hundred people, before and after a frame
/// is decoded.
const MAX_INCOMING_BYTES: usize = 16 * 1024;

pub(crate) fn router(discord: &Discord) -> Router {
    Router::new()
        .route("/gateway", get(connect))
        .route("/gateway/", get(connect))
        .with_state(discord.clone())
}

#[derive(Clone, Default, Deserialize)]
struct Wish {
    v: Option<u8>,
    encoding: Option<String>,
    compress: Option<String>,
}

async fn connect(
    State(discord): State<Discord>,
    Query(wish): Query<Wish>,
    stopping: MaybeStopping,
    parts: Parts,
    upgrade: WebSocketUpgrade,
) -> Response {
    let hub = &discord.app.hub;
    let address = bridge::address(&parts, &discord.app);
    if discord.app.limiter.exhausted(Class::HelloFailure, &address) {
        return StatusCode::TOO_MANY_REQUESTS.into_response();
    }
    if !hub.admit_memory() {
        return StatusCode::SERVICE_UNAVAILABLE.into_response();
    }
    let Some(pending) = hub.try_hold_pending_bot(&address) else {
        return StatusCode::TOO_MANY_REQUESTS.into_response();
    };
    let origin = Origin::of(&parts.headers);
    let opening = socket::Opening {
        version: wish.v.unwrap_or(10),
        encoding: wish.encoding,
        packing: wish.compress,
        origin,
        address,
    };
    upgrade
        .max_message_size(MAX_INCOMING_BYTES)
        .max_frame_size(MAX_INCOMING_BYTES)
        .read_buffer_size(4 * 1024)
        .on_upgrade(move |socket| socket::serve(socket, discord, opening, (pending, stopping)))
}
