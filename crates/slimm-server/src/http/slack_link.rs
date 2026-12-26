// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Linking a Slack account through "Sign in with Slack", which is OpenID Connect (decision 0164).
//!
//! Who somebody is there takes their id and that of their workspace: Slack promises an id to be
//! somebody's own within a workspace only, and anybody can open a workspace. Nothing but the
//! `openid` scope is asked for, so no name, address or picture arrives, and the token is dropped
//! unused: the answer that carries it says who they are already.

use std::sync::Arc;
use std::time::Duration;

use axum::Router;
use axum::extract::{DefaultBodyLimit, Extension, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::response::Response;
use axum::routing::{delete, get, post};
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use serde::Deserialize;
use serde_json::Value;
use slimm_slack_reader::{person_number, workspace_number};

use super::AppState;
use super::error::ApiError;
use super::extract::{Authed, AuthedLimited, Json, Query, WRITE, enforce};
use super::link_handoff::{BODY_LIMIT, CompleteBody, account_from, link_error, take_pending};
use super::link_proof::{self, CallbackQuery, Proven, Service, StartDto};
use super::linked_accounts::LinkedAccountDto;
use crate::config::Config;
use crate::discord::import;
use crate::ratelimit::Class;
use crate::store::now_ms;
use crate::store::slack_link::SlackIdentity;

pub(super) const SLACK: &str = "slack";
const SERVICE: Service = Service {
    name: SLACK,
    label: "Slack",
    longest_code: 256,
};
const SLACK_ADDRESS: &str = "https://slack.com";
/// Who signs, wherever a test points the address.
const ISSUER: &str = "https://slack.com";
const TIMEOUT: Duration = Duration::from_secs(10);
/// How far this server's clock and Slack's may be apart.
const SKEW_S: i64 = 120;
/// Longer than any id Slack has.
const LONGEST_ID: usize = 32;

/// The configured Slack app, or nothing when linking is off. An `Extension` like `DiscordLinks`.
#[derive(Clone)]
pub struct SlackLinks {
    inner: Arc<SlackApp>,
}

struct SlackApp {
    client_id: String,
    client_secret: String,
    redirect_uri: String,
    address: String,
    http: reqwest::Client,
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
        let address = config.slack_url.as_deref().unwrap_or(SLACK_ADDRESS);
        Ok(Some(Self::at(address, (id, secret), redirect)?))
    }

    /// Reads from Slack at `address`; tests point it at a local fake.
    pub fn at(
        address: &str,
        (client_id, client_secret): (&str, &str),
        redirect_uri: &str,
    ) -> anyhow::Result<Self> {
        let http = reqwest::Client::builder()
            .timeout(TIMEOUT)
            .redirect(reqwest::redirect::Policy::none())
            .build()?;
        url::Url::parse(address)?;
        Ok(Self {
            inner: Arc::new(SlackApp {
                client_id: client_id.to_owned(),
                client_secret: client_secret.to_owned(),
                redirect_uri: redirect_uri.to_owned(),
                address: address.trim_end_matches('/').to_owned(),
                http,
            }),
        })
    }

    fn authorize_url(&self, state: &str) -> String {
        let app = &self.inner;
        let mut url = url::Url::parse(&format!("{}/openid/connect/authorize", app.address))
            .expect("the address was parsed when it was set");
        url.query_pairs_mut()
            .append_pair("response_type", "code")
            .append_pair("client_id", &app.client_id)
            .append_pair("scope", "openid")
            .append_pair("redirect_uri", &app.redirect_uri)
            .append_pair("state", state)
            .append_pair("nonce", &nonce_of(state));
        url.into()
    }

    async fn prove(&self, code: &str, state: &str) -> anyhow::Result<Proven> {
        let app = &self.inner;
        let answer: TokenAnswer = app
            .http
            .post(format!("{}/api/openid.connect.token", app.address))
            .form(&[
                ("client_id", app.client_id.as_str()),
                ("client_secret", app.client_secret.as_str()),
                ("grant_type", "authorization_code"),
                ("code", code),
                ("redirect_uri", app.redirect_uri.as_str()),
            ])
            .send()
            .await?
            .error_for_status()?
            .json()
            .await?;
        if !answer.ok {
            let why: String = answer.error.unwrap_or_default().chars().take(64).collect();
            anyhow::bail!("Slack refused the code: {why:?}");
        }
        let token = answer.id_token.unwrap_or_default();
        let (team, user) =
            identity_in(&token, &app.client_id, &nonce_of(state), now_ms() / 1000)
                .map_err(|why| anyhow::anyhow!("the identity from Slack does not count: {why}"))?;
        Ok(proven(&team, &user))
    }
}

/// The two ids that say who somebody is, in the shape a link keeps.
fn proven(team: &str, user: &str) -> Proven {
    let identity = SlackIdentity {
        workspace: workspace_number(team).0,
        person: person_number(user).0,
    };
    Proven {
        external_id: identity.to_string(),
        username: user.to_owned(),
        display_name: None,
        avatar_hash: None,
    }
}

/// The nonce of a visit follows from its state, which is secret, random and spent on return, so
/// there is nothing more to keep.
fn nonce_of(state: &str) -> String {
    crate::auth::hash_secret(&format!("slack-nonce:{state}"))
}

#[derive(Deserialize)]
struct TokenAnswer {
    ok: bool,
    error: Option<String>,
    id_token: Option<String>,
}

/// Workspace and person of an id token. It came straight from Slack over TLS in answer to our
/// secret, so OpenID Connect Core 3.1.3.7 lets that stand for its signature; the rest is checked.
fn identity_in(
    token: &str,
    client_id: &str,
    nonce: &str,
    now_s: i64,
) -> Result<(String, String), &'static str> {
    let payload = token.split('.').nth(1).ok_or("no token")?;
    let payload = URL_SAFE_NO_PAD.decode(payload).map_err(|_| "no token")?;
    let claims: Value = serde_json::from_slice(&payload).map_err(|_| "no token")?;
    let is_ours = match &claims["aud"] {
        Value::Array(all) => all.len() == 1 && all[0] == client_id,
        one => one == client_id,
    };
    if claims["iss"] != ISSUER {
        return Err("another issuer");
    }
    if !is_ours {
        return Err("meant for another app");
    }
    if claims["nonce"] != nonce {
        return Err("from another sign-in");
    }
    if claims["exp"]
        .as_i64()
        .is_none_or(|exp| exp + SKEW_S < now_s)
    {
        return Err("too old");
    }
    if claims["iat"]
        .as_i64()
        .is_none_or(|iat| iat > now_s + SKEW_S)
    {
        return Err("from the future");
    }
    let id = |name: &str| {
        let id = claims[name].as_str().filter(|id| is_id(id));
        id.map(str::to_owned).ok_or("it does not say who, or where")
    };
    let (team, user) = (
        id("https://slack.com/team_id")?,
        id("https://slack.com/user_id")?,
    );
    // Somebody in an Enterprise organization can have two ids, and only one is in an export.
    if claims["sub"] != user {
        return Err("it names two people");
    }
    Ok((team, user))
}

fn is_id(id: &str) -> bool {
    (1..=LONGEST_ID).contains(&id.len()) && id.bytes().all(|b| b.is_ascii_alphanumeric())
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
) -> Result<Json<StartDto>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::AccountLink)?;
    let Some(Extension(slack)) = slack else {
        return Err(ApiError::NotConfigured(
            "Slack linking is not set up on this server",
        ));
    };
    let address = |link_state: &str| slack.authorize_url(link_state);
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
        import::announce_claim(&state, ctx.user_id, claim);
    }
    Ok(Json(account.into()))
}

async fn unlink(
    State(state): State<AppState>,
    parts: Parts,
    Authed(ctx): Authed,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    state.store.unlink_account(ctx.user_id, SLACK).await?;
    Ok(StatusCode::NO_CONTENT)
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    fn token(change: impl FnOnce(&mut Value)) -> String {
        let mut claims = json!({ "iss": ISSUER, "sub": "U1", "aud": "client", "nonce": "n",
            "iat": 1000, "exp": 1300, "https://slack.com/team_id": "T1", "https://slack.com/user_id": "U1" });
        change(&mut claims);
        format!("e30.{}.c2ln", URL_SAFE_NO_PAD.encode(claims.to_string()))
    }

    fn read(token: &str) -> Result<(String, String), &'static str> {
        identity_in(token, "client", "n", 1100)
    }

    #[test]
    fn a_whole_token_says_who_and_where() {
        let both = Ok(("T1".to_owned(), "U1".to_owned()));
        assert_eq!(read(&token(|_| ())), both);
        assert_eq!(read(&token(|c| c["aud"] = json!(["client"]))), both);
    }

    #[test]
    fn a_token_that_is_not_for_this_visit_says_nothing() {
        let wrong: [(&str, Value); 13] = [
            ("iss", json!("https://slack.example")),
            ("aud", json!("another")),
            ("aud", json!(["client", "another"])),
            ("nonce", json!("m")),
            ("nonce", Value::Null),
            ("exp", json!(900)),
            ("exp", Value::Null),
            ("iat", json!(9000)),
            ("sub", json!("W1")),
            ("https://slack.com/team_id", Value::Null),
            ("https://slack.com/team_id", json!("T1:2")),
            ("https://slack.com/user_id", json!("")),
            ("https://slack.com/user_id", json!("U".repeat(33))),
        ];
        for (claim, value) in wrong {
            let said = read(&token(|c| c[claim] = value.clone()));
            assert!(said.is_err(), "{claim}: {value}");
        }
        for broken in ["", "a.b.c", "e30.e30.", "x"] {
            assert!(read(broken).is_err(), "{broken}");
        }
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
