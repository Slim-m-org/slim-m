// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The browser's half of linking an account, the same for every service with an OAuth code.
//!
//! How somebody's identity was proven is known to the service alone (`DiscordLinks`,
//! `SlackLinks`): it says where to send the browser and turns what comes back into a [`Proven`].
//! Everything after that, from the handoff to the claim, goes by the [`Proven`] and nothing else.

use std::future::Future;

use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::response::Response;
use serde::{Deserialize, Serialize};

use super::AppState;
use super::error::ApiError;
use super::extract::Json;
use super::invite_page::request_origin;
use super::link_handoff::handoff_page;
use super::page_shell::{escape, respond, shell};
use crate::ids::UserId;
use crate::store::{PendingLink, now_ms};

pub(super) const STATE_LIFETIME_MS: i64 = 10 * 60 * 1000;
pub(super) const MAX_NAME_CHARS: usize = 64;

/// Who somebody is at a service.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct Proven {
    pub external_id: String,
    pub username: String,
    pub display_name: Option<String>,
    /// Slack only.
    pub workspace: Option<String>,
    pub avatar_hash: Option<String>,
    /// A sign-in portal said so, which the operator can look up later.
    pub by_portal: bool,
}

/// A service by its wire name and the one people read.
#[derive(Debug, Clone, Copy)]
pub(super) struct Service {
    pub name: &'static str,
    pub label: &'static str,
    /// The longest answer taken from its callback.
    pub longest_code: usize,
}

#[derive(Serialize)]
pub(super) struct StartDto {
    url: String,
    /// How long the visit this begins stays valid, so an app can stop waiting for it.
    expires_in_seconds: i64,
}

/// Ties a visit to the service to `member`, and answers where the browser goes.
pub(super) async fn begin(
    state: &AppState,
    member: UserId,
    service: Service,
    address: impl FnOnce(&str) -> String,
) -> Result<Json<StartDto>, ApiError> {
    let link_state = crate::auth::generate_secret();
    let until = now_ms() + STATE_LIFETIME_MS;
    let made = state
        .store
        .create_link_state(member, service.name, &link_state, until);
    made.await?;
    Ok(Json(StartDto {
        url: address(&link_state),
        expires_in_seconds: STATE_LIFETIME_MS / 1000,
    }))
}

#[derive(Deserialize)]
pub(super) struct CallbackQuery {
    pub code: Option<String>,
    pub state: Option<String>,
    pub error: Option<String>,
    /// In place of a code: what the host of this server says about who came, and its proof.
    pub who: Option<String>,
    pub proof: Option<String>,
    /// The proof of a host that is on the line, the only one that counts there.
    pub host_proof: Option<String>,
}

/// What the browser tab shows when there is nothing to hand back. Fixed text
/// only: nothing from the request is echoed into the page.
pub(super) fn page(status: StatusCode, message: &str) -> Response {
    let inner = format!("<p>{}</p>", escape(message));
    respond(status, shell("slim-m", &inner, ""))
}

/// Spends the state, has the service prove who came back and holds that for the app of the
/// member who began. `prove` gets the code and the state; without it, linking is off.
pub(super) async fn arrive<P>(
    state: &AppState,
    parts: &Parts,
    service: Service,
    query: CallbackQuery,
    prove: Option<impl FnOnce(String, String) -> P>,
) -> Result<Response, ApiError>
where
    P: Future<Output = anyhow::Result<Proven>>,
{
    if let Some(page) = only_reads(state) {
        return Ok(page);
    }
    let label = service.label;
    let Some(prove) = prove else {
        let words = format!("{label} linking is not set up on this server.");
        return Ok(page(StatusCode::NOT_IMPLEMENTED, &words));
    };
    let Some(link_state) = query.state.filter(|s| s.len() <= 128) else {
        return Ok(page(
            StatusCode::BAD_REQUEST,
            "This link is not valid. Start again from slim-m.",
        ));
    };
    let begun = state.store.take_link_state(&link_state, service.name);
    let Some(user_id) = begun.await? else {
        return Ok(page(
            StatusCode::BAD_REQUEST,
            "This link has expired or was already used. Start again from slim-m.",
        ));
    };
    if query.error.is_some() {
        return Ok(page(
            StatusCode::OK,
            "Linking was cancelled. You can close this tab.",
        ));
    }
    let Some(code) = query
        .code
        .filter(|c| !c.is_empty() && c.len() <= service.longest_code)
    else {
        let words = format!("{label} sent no code. Start again from slim-m.");
        return Ok(page(StatusCode::BAD_REQUEST, &words));
    };
    let proven = match prove(code, link_state).await {
        Ok(proven) => proven,
        Err(error) => {
            tracing::warn!(%error, service = service.name, "an account could not be read for a link");
            let words = format!("{label} did not answer. Try again in a moment.");
            return Ok(page(StatusCode::BAD_GATEWAY, &words));
        }
    };
    if proven.by_portal {
        let noted = state.store.note_portal_proof(user_id, service.name);
        noted.await?;
    }
    let pending = PendingLink {
        user_id,
        external_id: proven.external_id,
        username: proven.username,
        display_name: proven.display_name,
        workspace: proven.workspace,
        avatar_hash: proven.avatar_hash,
    };
    hand_over(state, parts, service, &pending).await
}

/// Nothing can be linked while the server only reads, so there is no code either. What came back
/// is not looked at, and the same address works once the server takes changes again.
pub(super) fn only_reads(state: &AppState) -> Option<Response> {
    let words = "This Space is read-only at the moment. Reload this page in a few minutes.";
    let is_read_only = state.hub.is_read_only();
    is_read_only.then(|| page(StatusCode::SERVICE_UNAVAILABLE, words))
}

/// Holds who came back for the app of the member who began, and shows the way there.
pub(super) async fn hand_over(
    state: &AppState,
    parts: &Parts,
    service: Service,
    pending: &PendingLink,
) -> Result<Response, ApiError> {
    let Some(member) = state.store.user_profile(pending.user_id).await? else {
        return Ok(page(
            StatusCode::BAD_REQUEST,
            "The account that began this is gone.",
        ));
    };
    let until = now_ms() + STATE_LIFETIME_MS;
    let held = state
        .store
        .create_link_handoff(service.name, pending, until);
    let code = held.await?;
    let origin = request_origin(parts);
    let page = handoff_page(service, &code, &member.username, origin.as_deref());
    Ok(respond(StatusCode::OK, page))
}
