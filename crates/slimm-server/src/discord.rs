// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The Discord-compatible bot API: a bot written for Discord connects here with
//! only the address changed. See docs/discord-compat/design.md.
//!
//! - [`first_use`] keeps all of it unmade until a Space needs it.
//! - [`rest`] answers under `/api`, [`gateway`] sends events at `/gateway`, [`cdn`] serves files.
//! - [`native`] is how both act: requests to this server's own routes, made in the process.
//! - [`view`] turns what those answer into Discord's objects, [`compose`] goes the other way.
//! - [`ids`] translates every id.
//! - [`voice`] lets a bot into calls, with the bridge that carries its sound.
//! - [`import`] copies a whole Discord server into this Space, and is apart from the rest.
//!
//! Nothing here decides who may do or see what; the native routes and the native
//! socket's filter do.

use std::sync::Arc;

use axum::Router;
use axum::middleware::from_fn_with_state;

use crate::http::guard_panics;
use crate::http::load_limits::{INFLIGHT_WAIT, MAX_INFLIGHT_REQUESTS, cap_inflight};
use crate::http::read_only;
use crate::state::AppState;
use crate::store::Store;

pub(crate) mod cdn;
pub(crate) mod channel_extras;
pub(crate) mod commands;
pub(crate) mod compose;
pub(crate) mod door;
mod edited_files;
pub(crate) mod extras;
pub(crate) mod fault;
mod first_use;
mod forwarding;
pub(crate) mod gateway;
pub(crate) mod ids;
pub mod import;
pub(crate) mod interactions;
mod known_tokens;
pub mod link;
pub(crate) mod native;
pub(crate) mod origin;
mod owner_stop;
pub(crate) mod posting;
pub(crate) mod rest;
pub(crate) mod sign_in;
pub(crate) mod view;
pub(crate) mod voice;

/// What every Discord-shaped handler shares. Cloning is cheap.
#[derive(Clone)]
pub(crate) struct Discord(Arc<Inner>);

pub(crate) struct Inner {
    pub(crate) app: AppState,
    /// This server's own router, for calls made in the process.
    pub(crate) native: Router,
    known_tokens: known_tokens::KnownTokens,
    pub(crate) sessions: gateway::Sessions,
    pub(crate) calls: voice::Calls,
}

impl std::ops::Deref for Discord {
    type Target = Inner;

    fn deref(&self) -> &Inner {
        &self.0
    }
}

/// Adds the Discord-shaped routes beside the native ones, unless the operator closed them.
pub(crate) fn mount(native: Router, app: AppState) -> Router {
    match app.hub.listening_bots().is_closed() {
        true => native,
        false => first_use::router(native, app),
    }
}

/// To be called before a bot or a copy sees the first number. It looks through all places and
/// roles, and finds something at most once in the life of a Space.
async fn settle_old_numbers(store: &Store) -> anyhow::Result<()> {
    let twins = store.settle_old_discord_numbers().await?;
    if twins > 0 {
        tracing::info!(twins, "places and roles got a Discord number of their own");
    }
    Ok(())
}

/// The routes themselves, with `native` behind them.
fn everything(native: Router, app: AppState) -> Router {
    let discord = Discord(Arc::new(Inner {
        app,
        native: native.clone(),
        known_tokens: known_tokens::KnownTokens::default(),
        sessions: gateway::Sessions::default(),
        calls: voice::Calls::default(),
    }));
    let rest = rest::router(&discord);
    let others = cdn::router(&discord)
        .merge(gateway::router(&discord))
        .merge(voice::router(&discord));
    let others = cap_inflight(others, MAX_INFLIGHT_REQUESTS, INFLIGHT_WAIT);
    let gate = from_fn_with_state(discord.0.app.hub.clone(), read_only::gate_discord);
    let rest = rest.route_layer(gate);
    // Behind the others and not merged with them, which would copy every native route.
    guard_panics(rest.merge(others)).fallback_service(native)
}
