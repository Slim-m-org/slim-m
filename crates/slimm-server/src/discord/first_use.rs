// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The door of the Discord-compatible API. Behind it nothing is made, read or running until a
//! call comes to a Space that somebody connected something to; most never have one
//! (docs/decisions/0160-the-compatible-api-is-made-on-first-use.md).
//!
//! No event is lost on the way in: a bot hears of what happens from the moment its session
//! starts, and that is a call that has passed this door.

use std::sync::Arc;

use axum::Router;
use axum::extract::{Request, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use slimm_discord::error;
use tokio::sync::OnceCell;
use tower::ServiceExt;

use super::fault::{Answer, Fault};
use crate::state::AppState;

struct Door {
    app: AppState,
    native: Router,
    /// All of it, once it was needed.
    behind: OnceCell<Router>,
}

/// `native` with the compatible API beside it.
pub(super) fn router(native: Router, app: AppState) -> Router {
    let door = Arc::new(Door {
        app,
        native,
        behind: OnceCell::new(),
    });
    // The one address with a route of its own: `/version` finds the API by it without a call.
    Router::new()
        .route("/gateway", get(pass))
        .fallback(pass)
        .with_state(door)
}

/// The part a path belongs to, if it is not a native one.
fn part_of(path: &str) -> Option<&str> {
    let first = path.strip_prefix('/')?.split('/').next()?;
    ["api", "cdn", "gateway"].contains(&first).then_some(first)
}

async fn pass(State(door): State<Arc<Door>>, mut request: Request) -> Response {
    super::voice::from_root(&mut request);
    let Some(part) = part_of(request.uri().path()) else {
        return door.native.clone().oneshot(request).await.into_response();
    };
    match door.behind().await {
        Ok(Some(all)) => all.clone().oneshot(request).await.into_response(),
        Ok(None) if part == "cdn" => StatusCode::NOT_FOUND.into_response(),
        Ok(None) => Fault::from(error::UNAUTHORIZED).into_response(),
        Err(fault) => fault.into_response(),
    }
}

impl Door {
    /// `None` while nobody could have a token for it.
    async fn behind(&self) -> Answer<Option<&Router>> {
        if let Some(all) = self.behind.get() {
            return Ok(Some(all));
        }
        if !self.app.store.may_have_discord_callers().await? {
            return Ok(None);
        }
        let make = || async {
            super::settle_old_numbers(&self.app.store).await?;
            anyhow::Ok(super::everything(self.native.clone(), self.app.clone()))
        };
        Ok(Some(self.behind.get_or_try_init(make).await?))
    }
}
