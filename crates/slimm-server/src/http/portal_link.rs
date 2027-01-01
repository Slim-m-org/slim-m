// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Linking Discord or Slack through a sign-in portal, for a server without an application of its
//! own there (decision 0166). The portal sends the browser back with a signed proof of who that is.

use std::collections::HashMap;
use std::sync::{Arc, PoisonError};
use std::time::Duration;

use anyhow::{Context, ensure};
use axum::Router;
use axum::extract::rejection::FormRejection;
use axum::extract::{Extension, Form, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::response::Response;
use axum::routing::get;
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use ed25519_dalek::{Signature, VerifyingKey};
use hmac::{Hmac, Mac as _};
use serde::Deserialize;
use sha2::{Digest as _, Sha256};
use slimm_slack_signin::is_id;
use tokio::sync::Mutex;
use url::Url;

use super::AppState;
use super::error::ApiError;
use super::extract::{Json, Query, enforce};
use super::link_proof::{self, CallbackQuery, MAX_NAME_CHARS, Proven, Service, StartDto};
use super::linked_accounts::SERVICE as DISCORD;
use super::slack_link::{self, SERVICE as SLACK};
use crate::config::Config;
use crate::hidden_chars::name_from_elsewhere;
use crate::ids::UserId;
use crate::ratelimit::Class;
use crate::store::now_ms;

const TIMEOUT: Duration = Duration::from_secs(10);
const LONGEST_PROOF: usize = 4096;
const MOST_KEY_BYTES: usize = 64 * 1024;
const TOKEN_TYPE: &str = "slimm-link+jwt";
/// How far this server's clock and the portal's may be apart.
const SKEW_S: i64 = 120;
/// Keys count for a day, so a key the portal takes away is forgotten by then.
const KEYS_LAST_MS: i64 = 24 * 60 * 60 * 1000;
const ASK_AGAIN_AFTER_MS: i64 = 60 * 1000;
/// What the portal offers is looked at this often while people use the app.
const OFFER_LASTS_MS: i64 = 10 * 60 * 1000;

/// The configured portal, or nothing. An `Extension` like `DiscordLinks` and `SlackLinks`, each
/// of which goes before it.
#[derive(Clone)]
pub struct PortalLinks {
    inner: Arc<Portal>,
}

struct Portal {
    address: String,
    /// This server as the portal names it, from the settings: a request could claim any host.
    own: String,
    http: reqwest::Client,
    keys: Mutex<Keys>,
    /// The services it offered when last asked, readable while it is being asked.
    offer: std::sync::Mutex<Offer>,
}

#[derive(Default)]
struct Offer {
    services: Vec<String>,
    looked_at: Option<i64>,
}

#[derive(Default)]
struct Keys {
    known: HashMap<String, VerifyingKey>,
    read_at: Option<i64>,
    asked_at: Option<i64>,
}

/// The same addresses that the portal takes, so a wrong one shows at the start and not on its page.
fn origin(text: &str) -> anyhow::Result<String> {
    ensure!(text.len() <= 300, "the address is too long");
    let url = Url::parse(text)?;
    let bare = url.path() == "/" && url.query().is_none() && url.fragment().is_none();
    ensure!(
        bare && url.username().is_empty() && url.password().is_none(),
        "more than an address"
    );
    let is_public = url.scheme() == "https" && url.domain().is_some_and(is_plain);
    let is_here = match url.host() {
        Some(url::Host::Domain(name)) => name == "localhost",
        Some(url::Host::Ipv4(ip)) => ip.is_loopback(),
        Some(url::Host::Ipv6(ip)) => ip.is_loopback(),
        None => false,
    };
    ensure!(is_public || is_here, "not an https address with a name");
    Ok(url.origin().ascii_serialization())
}

/// Letters, digits and hyphens, which is what the name of a server on the internet is made of.
fn is_plain(name: &str) -> bool {
    let is_label = |label: &str| {
        let mut bytes = label.bytes();
        !label.is_empty() && bytes.all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
    };
    name.contains('.') && name.split('.').all(is_label)
}

impl PortalLinks {
    /// `None` without a portal in the settings.
    pub fn new(config: &Config) -> anyhow::Result<Option<Self>> {
        let Some(portal) = config.link_portal.as_deref() else {
            return Ok(None);
        };
        let own = config.public_address.as_deref();
        let own = own.context("SLIMM_LINK_PORTAL needs SLIMM_PUBLIC_ADDRESS as well")?;
        Self::at(portal, own).map(Some)
    }

    /// Asks the portal at this address, as the server at `own`.
    pub fn at(portal: &str, own: &str) -> anyhow::Result<Self> {
        let http = reqwest::Client::builder()
            .timeout(TIMEOUT)
            .redirect(reqwest::redirect::Policy::none())
            .build()?;
        Ok(Self {
            inner: Arc::new(Portal {
                address: origin(portal).context("SLIMM_LINK_PORTAL")?,
                own: origin(own).context("SLIMM_PUBLIC_ADDRESS")?,
                http,
                keys: Mutex::default(),
                offer: std::sync::Mutex::default(),
            }),
        })
    }

    /// Whether the portal offered this service when last asked. It is asked again beside this,
    /// so nobody waits for it.
    pub(super) fn offers(&self, service: &str) -> bool {
        let now = now_ms();
        let mut offer = self.inner.offer();
        let is_old = offer.looked_at.is_none_or(|at| now - at >= OFFER_LASTS_MS);
        if is_old {
            offer.looked_at = Some(now);
            let portal = self.inner.clone();
            crate::blocking::detached(async move { portal.look(now).await });
        }
        offer.services.iter().any(|one| one == service)
    }

    /// What can be told at the start: whether the portal answers, and whether the address of this
    /// server is the final one, because a form does not survive being sent on.
    pub async fn check(&self) {
        self.look().await;
        if self.inner.is_sent_on().await {
            tracing::warn!(
                "SLIMM_PUBLIC_ADDRESS sends visitors on to another address, so linking through \
                 the portal fails; set it to the address they end up at"
            );
        }
    }

    /// Asks the portal once, before the first client wants to know.
    pub async fn look(&self) {
        if let Err(error) = self.inner.look(now_ms()).await {
            tracing::warn!(%error, "the sign-in portal does not answer");
        }
    }

    /// Asks the portal first, so one that is down is noticed here and not on a dead page.
    pub(super) async fn begin(
        &self,
        state: &AppState,
        member: UserId,
        service: Service,
    ) -> Result<Json<StartDto>, ApiError> {
        if let Err(error) = self.inner.look(now_ms()).await {
            tracing::warn!(%error, "the sign-in portal does not answer");
            return Err(ApiError::Coded {
                status: StatusCode::BAD_GATEWAY,
                message: "the sign-in page does not answer, \"This was me\" works without it",
                code: "sign_in_down",
            });
        }
        if !self.offers(service.name) {
            return Err(ApiError::Conflict(
                "this sign-in is not offered at the moment, \"This was me\" works without it",
            ));
        }
        let secret = state.store.link_portal_key().await?;
        let address = |link_state: &str| self.inner.start_url(service, link_state, &secret);
        link_proof::begin(state, member, service, address).await
    }
}

/// The hash of a verifier that only this server can make from the state of a visit.
fn challenge_of(state: &str, secret: &[u8; 32]) -> String {
    let mut verifier = <Hmac<Sha256>>::new_from_slice(secret).expect("hmac takes any key length");
    verifier.update(state.as_bytes());
    URL_SAFE_NO_PAD.encode(Sha256::digest(verifier.finalize().into_bytes()))
}

#[derive(Deserialize)]
struct Header {
    alg: String,
    typ: String,
    kid: String,
}

#[derive(Deserialize)]
struct Claims {
    iss: String,
    aud: String,
    service: String,
    sub: String,
    /// Discord only.
    username: Option<String>,
    name: Option<String>,
    /// Slack only; a portal from before it told names leaves both out.
    workspace: Option<String>,
    state: String,
    challenge: String,
    iat: i64,
    exp: i64,
}

#[derive(Deserialize)]
struct Published {
    keys: Vec<PublishedKey>,
    /// Ours, not of the standard: what people can sign in with there.
    services: Vec<String>,
}

#[derive(Deserialize)]
struct PublishedKey {
    kid: String,
    crv: String,
    x: String,
}

impl PublishedKey {
    fn read(self) -> Option<(String, VerifyingKey)> {
        let bytes = URL_SAFE_NO_PAD.decode(self.x).ok()?;
        let key = VerifyingKey::from_bytes(&bytes.try_into().ok()?).ok()?;
        (self.crv == "Ed25519").then_some((self.kid, key))
    }
}

fn part<T: serde::de::DeserializeOwned>(text: &str) -> anyhow::Result<T> {
    Ok(serde_json::from_slice(&URL_SAFE_NO_PAD.decode(text)?)?)
}

impl Portal {
    fn start_url(&self, service: Service, state: &str, secret: &[u8; 32]) -> String {
        let mut url = Url::parse(&format!("{}/start", self.address))
            .expect("the address was parsed when it was set");
        url.query_pairs_mut()
            .append_pair("service", service.name)
            .append_pair("space", &self.own)
            .append_pair("state", state)
            .append_pair("challenge", &challenge_of(state, secret));
        url.into()
    }

    fn offer(&self) -> std::sync::MutexGuard<'_, Offer> {
        self.offer.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Reads what the portal publishes, unless that was done within the last minute.
    async fn look(&self, now: i64) -> anyhow::Result<()> {
        let mut keys = self.keys.lock().await;
        if keys
            .asked_at
            .is_none_or(|at| now - at >= ASK_AGAIN_AFTER_MS)
        {
            return self.read(&mut keys, now).await;
        }
        ensure!(
            keys.read_at == keys.asked_at,
            "the portal did not answer a moment ago"
        );
        Ok(())
    }

    async fn read(&self, keys: &mut Keys, now: i64) -> anyhow::Result<()> {
        keys.asked_at = Some(now);
        let (known, services) = self.published().await?;
        keys.known = known;
        keys.read_at = Some(now);
        *self.offer() = Offer {
            services,
            looked_at: Some(now),
        };
        Ok(())
    }

    /// Whether our own address answers with another one. Silence is fine: not every server
    /// reaches itself from inside.
    async fn is_sent_on(&self) -> bool {
        let own = format!("{}/links/portal/callback", self.own);
        let answer = self.http.get(own).send().await;
        answer.is_ok_and(|answer| answer.status().is_redirection())
    }

    async fn key(&self, name: &str, now: i64) -> anyhow::Result<Option<VerifyingKey>> {
        let mut keys = self.keys.lock().await;
        let is_fresh = keys.read_at.is_some_and(|at| now - at < KEYS_LAST_MS);
        let is_known = keys.known.contains_key(name);
        let may_ask = keys
            .asked_at
            .is_none_or(|at| now - at >= ASK_AGAIN_AFTER_MS);
        if (!is_fresh || !is_known) && may_ask {
            self.read(&mut keys, now).await?;
        } else {
            ensure!(is_fresh, "the portal gave no keys a moment ago");
        }
        Ok(keys.known.get(name).copied())
    }

    async fn published(&self) -> anyhow::Result<(HashMap<String, VerifyingKey>, Vec<String>)> {
        let asked = self
            .http
            .get(format!("{}/.well-known/jwks.json", self.address));
        let mut answer = asked.send().await?.error_for_status()?;
        let mut body = Vec::new();
        while let Some(more) = answer.chunk().await? {
            body.extend_from_slice(&more);
            ensure!(body.len() <= MOST_KEY_BYTES, "too many keys");
        }
        let published: Published = serde_json::from_slice(&body)?;
        let keys: HashMap<_, _> = published
            .keys
            .into_iter()
            .filter_map(PublishedKey::read)
            .collect();
        ensure!(!keys.is_empty(), "no key that can be used");
        Ok((keys, published.services))
    }

    /// Who the proof says somebody is, if this portal made it for this server and this visit.
    async fn prove(
        &self,
        service: Service,
        proof: &str,
        state: &str,
        secret: &[u8; 32],
        now: i64,
    ) -> anyhow::Result<Proven> {
        let (signed, signature) = proof.rsplit_once('.').context("no proof")?;
        let (header, claims) = signed.split_once('.').context("no proof")?;
        let header: Header = part(header)?;
        ensure!(
            header.alg == "EdDSA" && header.typ == TOKEN_TYPE,
            "another kind of token"
        );
        let key = self.key(&header.kid, now).await?;
        let key = key.context("signed with an unknown key")?;
        let signature = Signature::from_slice(&URL_SAFE_NO_PAD.decode(signature)?).ok();
        let signature = signature.context("a signature of another length")?;
        let is_signed = key.verify_strict(signed.as_bytes(), &signature).is_ok();
        ensure!(is_signed, "signed by somebody else");
        let claims: Claims = part(claims)?;
        ensure!(claims.iss == self.address, "from another portal");
        ensure!(claims.aud == self.own, "meant for another server");
        ensure!(claims.service == service.name, "of another service");
        ensure!(claims.state == state, "from another visit");
        ensure!(
            claims.challenge == challenge_of(state, secret),
            "not begun here"
        );
        let now = now / 1000;
        ensure!(claims.exp + SKEW_S >= now, "too old");
        ensure!(claims.iat - SKEW_S <= now, "from the future");
        claims.person()
    }
}

impl Claims {
    /// Who that is, in the shape a link through an own application has.
    fn person(self) -> anyhow::Result<Proven> {
        if self.service == SLACK.name {
            let (team, user) = self.sub.split_once(':').context("it does not say where")?;
            ensure!(is_id(team) && is_id(user), "it does not say who");
            return Ok(Proven {
                by_portal: true,
                ..slack_link::proven(
                    team,
                    user,
                    (self.name.as_deref(), self.workspace.as_deref()),
                )
            });
        }
        let is_number = self.sub.bytes().all(|b| b.is_ascii_digit());
        let is_right = is_number && (1..=20).contains(&self.sub.len());
        ensure!(is_right, "it does not say who");
        let short = |text: &str| name_from_elsewhere(text, MAX_NAME_CHARS);
        Ok(Proven {
            username: short(self.username.as_deref().context("it does not say who")?),
            display_name: self.name.as_deref().map(short),
            workspace: None,
            external_id: self.sub,
            avatar_hash: None,
            by_portal: true,
        })
    }
}

pub(super) fn routes() -> Router<AppState> {
    Router::new().route("/links/portal/callback", get(cancelled).post(proven))
}

/// What the portal sends back: a proof in the body of a form, or in the address that there is none.
#[derive(Deserialize)]
struct Answer {
    service: Option<String>,
    proof: Option<String>,
    state: Option<String>,
    error: Option<String>,
}

fn not_valid() -> Response {
    link_proof::page(
        StatusCode::BAD_REQUEST,
        "This link is not valid. Start again from slim-m.",
    )
}

/// The person said no. A proof counts only in a body, where no log and no history has it.
async fn cancelled(
    State(state): State<AppState>,
    parts: Parts,
    portal: Option<Extension<PortalLinks>>,
    Query(answer): Query<Answer>,
) -> Result<Response, ApiError> {
    enforce(&state, &parts, None, Class::InviteCheck)?;
    if answer.error.is_none() {
        return Ok(not_valid());
    }
    arrive(&state, &parts, portal, answer).await
}

async fn proven(
    State(state): State<AppState>,
    parts: Parts,
    portal: Option<Extension<PortalLinks>>,
    answer: Result<Form<Answer>, FormRejection>,
) -> Result<Response, ApiError> {
    enforce(&state, &parts, None, Class::InviteCheck)?;
    let Ok(Form(answer)) = answer else {
        return Ok(not_valid());
    };
    arrive(&state, &parts, portal, answer).await
}

async fn arrive(
    state: &AppState,
    parts: &Parts,
    portal: Option<Extension<PortalLinks>>,
    answer: Answer,
) -> Result<Response, ApiError> {
    if state.hub.is_read_only() {
        // A proof is old within minutes, so opening the page again would not do.
        return Ok(link_proof::page(
            StatusCode::SERVICE_UNAVAILABLE,
            "This Space is read-only at the moment. Start again from slim-m later.",
        ));
    }
    let named = |service: &Service| answer.service.as_deref() == Some(service.name);
    let Some(service) = [DISCORD, SLACK].into_iter().find(named) else {
        return Ok(not_valid());
    };
    let secret = state.store.link_portal_key().await?;
    let prove = portal.map(|Extension(portal)| {
        move |proof: String, link_state: String| async move {
            let portal = portal.inner;
            let proven = portal.prove(service, &proof, &link_state, &secret, now_ms());
            proven.await
        }
    });
    let service = Service {
        longest_code: LONGEST_PROOF,
        ..service
    };
    let query = CallbackQuery {
        code: answer.proof,
        state: answer.state,
        error: answer.error,
        who: None,
        proof: None,
        host_proof: None,
    };
    link_proof::arrive(state, parts, service, query, prove).await
}

#[cfg(test)]
#[path = "portal_link_tests.rs"]
mod tests;
