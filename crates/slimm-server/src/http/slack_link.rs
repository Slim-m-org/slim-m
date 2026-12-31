// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Linking a Slack account through "Sign in with Slack", which is OpenID Connect (decision 0164).
//!
//! Who somebody is there takes their id and that of their workspace: Slack promises an id to be
//! somebody's own within a workspace only, and anybody can open a workspace. What Slack is asked
//! stands in `slimm-slack-signin`, which the sign-in portal goes through as well.

use std::sync::Arc;

use axum::Router;
use axum::extract::{DefaultBodyLimit, Extension, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::response::Response;
use axum::routing::{delete, get, post};
use slimm_slack_reader::{person_number, workspace_number};
use slimm_slack_signin::{Person, SlackApp};

use super::AppState;
use super::error::ApiError;
use super::extract::{Authed, AuthedLimited, Json, Query, WRITE, enforce};
use super::link_handoff::{BODY_LIMIT, CompleteBody, account_from, link_error, take_pending};
use super::link_proof::{self, CallbackQuery, MAX_NAME_CHARS, Proven, Service, StartDto};
use super::linked_accounts::LinkedAccountDto;
use super::portal_link::PortalLinks;
use crate::config::Config;
use crate::discord::import;
use crate::hidden_chars::{draws_nothing, name_from_elsewhere};
use crate::ratelimit::Class;
use crate::store::now_ms;
use crate::store::slack_link::SlackIdentity;

pub(super) const SLACK: &str = "slack";
pub(super) const SERVICE: Service = Service {
    name: SLACK,
    label: "Slack",
    longest_code: 256,
};

/// The configured Slack app, or nothing when linking is off. An `Extension` like `DiscordLinks`.
#[derive(Clone)]
pub struct SlackLinks {
    inner: Arc<SlackApp>,
}

impl SlackLinks {
    /// `None` unless the client id, secret and redirect URI are all set.
    pub fn new(config: &Config) -> anyhow::Result<Option<Self>> {
        let (Some(id), Some(secret), Some(redirect)) = (
            config.slack_client_id.as_deref(),
            config.slack_client_secret.as_deref(),
            config.slack_redirect_uri.as_deref(),
        ) else {
            return Ok(None);
        };
        let address = config
            .slack_url
            .as_deref()
            .unwrap_or(slimm_slack_signin::SLACK);
        Ok(Some(Self::at(address, (id, secret), redirect)?))
    }

    /// Reads from Slack at `address`; tests point it at a local fake.
    pub fn at(address: &str, app: (&str, &str), redirect_uri: &str) -> anyhow::Result<Self> {
        let inner = Arc::new(SlackApp::at(address, app, redirect_uri)?);
        Ok(Self { inner })
    }

    async fn prove(&self, code: &str, state: &str) -> anyhow::Result<Proven> {
        let nonce = nonce_of(state);
        let who = self.inner.person(code, &nonce, now_ms() / 1000);
        let Person {
            team,
            user,
            name,
            workspace,
        } = who.await?;
        Ok(proven(
            &team,
            &user,
            (name.as_deref(), workspace.as_deref()),
        ))
    }
}

/// The two ids that say who somebody is, in the shape a link keeps, with the names for showing.
/// The ids alone say who: nothing is ever matched by a name.
pub(super) fn proven(
    team: &str,
    user: &str,
    (name, workspace): (Option<&str>, Option<&str>),
) -> Proven {
    let shown = |text: &str| {
        let text = name_from_elsewhere(text, MAX_NAME_CHARS);
        (!draws_nothing(&text)).then_some(text)
    };
    let identity = SlackIdentity {
        workspace: workspace_number(team).0,
        person: person_number(user).0,
    };
    Proven {
        external_id: identity.to_string(),
        username: user.to_owned(),
        display_name: name.and_then(shown),
        workspace: workspace.and_then(shown),
        avatar_hash: None,
        by_portal: false,
    }
}

/// The nonce of a visit follows from its state, which is secret, random and spent on return, so
/// there is nothing more to keep.
fn nonce_of(state: &str) -> String {
    crate::auth::hash_secret(&format!("slack-nonce:{state}"))
}

pub(super) fn routes() -> Router<AppState> {
    Router::new()
        .route("/me/links/slack/start", post(start))
        .route(
            "/me/links/slack/complete",
            post(complete).layer(DefaultBodyLimit::max(BODY_LIMIT)),
        )
        .route("/me/links/slack", delete(unlink))
        .route("/links/slack/callback", get(callback))
}

async fn start(
    State(state): State<AppState>,
    parts: Parts,
    Authed(ctx): Authed,
    slack: Option<Extension<SlackLinks>>,
    portal: Option<Extension<PortalLinks>>,
) -> Result<Json<StartDto>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::AccountLink)?;
    let Some(Extension(slack)) = slack else {
        if let Some(Extension(portal)) = portal {
            return portal.begin(&state, ctx.user_id, SERVICE).await;
        }
        return Err(ApiError::NotConfigured(
            "Slack linking is not set up on this server",
        ));
    };
    let address = |link_state: &str| slack.inner.sign_in(link_state, &nonce_of(link_state));
    link_proof::begin(&state, ctx.user_id, SERVICE, address).await
}

async fn callback(
    State(state): State<AppState>,
    parts: Parts,
    slack: Option<Extension<SlackLinks>>,
    Query(query): Query<CallbackQuery>,
) -> Result<Response, ApiError> {
    enforce(&state, &parts, None, Class::InviteCheck)?;
    let prove = slack.map(|Extension(slack)| {
        |code: String, link_state: String| async move { slack.prove(&code, &link_state).await }
    });
    link_proof::arrive(&state, &parts, SERVICE, query, prove).await
}

async fn complete(
    State(state): State<AppState>,
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Json(body): Json<CompleteBody>,
) -> Result<Json<LinkedAccountDto>, ApiError> {
    let pending = take_pending(&state, ctx.user_id, SLACK, &body.code).await?;
    let account = account_from(SLACK, pending, false);
    let identity: SlackIdentity = account.external_id.parse()?;
    let linked = state
        .store
        .link_slack_account(ctx.user_id, &account, identity);
    if let Some(claim) = linked.await.map_err(|err| link_error(SLACK, err))? {
        import::announce_claim(&state, ctx.user_id, claim).await;
    } else {
        import::link_changed(&state).await?;
    }
    super::joining::links_changed(&state, &ctx).await?;
    Ok(Json(account.into()))
}

async fn unlink(
    State(state): State<AppState>,
    parts: Parts,
    Authed(ctx): Authed,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    let was_linked = state.store.unlink_account(ctx.user_id, SLACK).await?;
    super::joining::links_changed(&state, &ctx).await?;
    if was_linked {
        import::link_changed(&state).await?;
    }
    Ok(StatusCode::NO_CONTENT)
}

#[cfg(test)]
mod tests {
    fn proven(team: &str, user: &str) -> super::Proven {
        super::proven(team, user, (None, None))
    }

    #[test]
    fn the_same_person_elsewhere_is_somebody_else() {
        assert_ne!(
            proven("T1", "U1").external_id,
            proven("T2", "U1").external_id
        );
        assert_eq!(proven("T1", "U1"), proven("T1", "U1"));
    }
}
