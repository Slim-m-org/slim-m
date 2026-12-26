// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Linking Discord through a sign-in portal, for a server without a Discord application of its
//! own (decision 0166). The portal sends the browser back with a signed proof of who that is.

use std::collections::HashMap;
use std::sync::Arc;
use std::time::Duration;

use anyhow::{Context, ensure};
use axum::Router;
use axum::extract::{Extension, State};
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
use tokio::sync::Mutex;
use url::Url;

use super::AppState;
use super::error::ApiError;
use super::extract::{Json, Query, enforce};
use super::link_proof::{self, CallbackQuery, MAX_NAME_CHARS, Proven, Service, StartDto};
use super::linked_accounts::SERVICE;
use crate::config::Config;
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

/// The configured portal, or nothing. An `Extension` like `DiscordLinks`, which goes before it.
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
}

#[derive(Default)]
struct Keys {
    known: HashMap<String, VerifyingKey>,
    read_at: Option<i64>,
    asked_at: Option<i64>,
}

fn origin(text: &str) -> anyhow::Result<String> {
    let url = Url::parse(text)?;
    let is_here = match url.host() {
        Some(url::Host::Domain(name)) => name == "localhost",
        Some(url::Host::Ipv4(ip)) => ip.is_loopback(),
        Some(url::Host::Ipv6(ip)) => ip.is_loopback(),
        None => false,
    };
    ensure!(url.scheme() == "https" || is_here, "not an https address");
    ensure!(
        url.path() == "/" && url.query().is_none(),
        "more than an address"
    );
    Ok(url.origin().ascii_serialization())
}

impl PortalLinks {
    /// `None` without a portal in the settings, or with a Discord application of our own.
    pub fn new(config: &Config) -> anyhow::Result<Option<Self>> {
        let Some(portal) = config.link_portal.as_deref() else {
            return Ok(None);
        };
        if super::linked_accounts::DiscordLinks::new(config)?.is_some() {
            tracing::info!("SLIMM_LINK_PORTAL is not used: there is a Discord application here");
            return Ok(None);
        }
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
            }),
        })
    }

    /// Asks for the keys first, so a portal that is down is noticed here and not on a dead page.
    pub(super) async fn begin(
        &self,
        state: &AppState,
        member: UserId,
    ) -> Result<Json<StartDto>, ApiError> {
        if let Err(error) = self.inner.key(None, now_ms()).await {
            tracing::warn!(%error, "the sign-in portal does not answer");
            return Err(ApiError::Later {
                status: StatusCode::SERVICE_UNAVAILABLE,
                message: "the Discord sign-in does not answer, try again later",
                code: "sign_in_down",
                retry_after_seconds: ASK_AGAIN_AFTER_MS / 1000,
            });
        }
        let secret = state.store.link_portal_key().await?;
        let address = |link_state: &str| self.inner.start_url(link_state, &secret);
        link_proof::begin(state, member, SERVICE, address).await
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
    username: String,
    name: Option<String>,
    state: String,
    challenge: String,
    iat: i64,
    exp: i64,
}

#[derive(Deserialize)]
struct Published {
    keys: Vec<PublishedKey>,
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
    fn start_url(&self, state: &str, secret: &[u8; 32]) -> String {
        let mut url = Url::parse(&format!("{}/start", self.address))
            .expect("the address was parsed when it was set");
        url.query_pairs_mut()
            .append_pair("service", SERVICE.name)
            .append_pair("space", &self.own)
            .append_pair("state", state)
            .append_pair("challenge", &challenge_of(state, secret));
        url.into()
    }

    /// The key of this name, or only a look at whether there are keys at all.
    async fn key(&self, name: Option<&str>, now: i64) -> anyhow::Result<Option<VerifyingKey>> {
        let mut keys = self.keys.lock().await;
        let is_fresh = keys.read_at.is_some_and(|at| now - at < KEYS_LAST_MS);
        let is_known = name.is_none_or(|name| keys.known.contains_key(name));
        let may_ask = keys
            .asked_at
            .is_none_or(|at| now - at >= ASK_AGAIN_AFTER_MS);
        if (!is_fresh || !is_known) && may_ask {
            keys.asked_at = Some(now);
            keys.known = self.published().await?;
            keys.read_at = Some(now);
        } else {
            ensure!(is_fresh, "the portal gave no keys a moment ago");
        }
        Ok(name.and_then(|name| keys.known.get(name).copied()))
    }

    async fn published(&self) -> anyhow::Result<HashMap<String, VerifyingKey>> {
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
        Ok(keys)
    }

    /// Who the proof says somebody is, if this portal made it for this server and this visit.
    async fn prove(
        &self,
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
        let key = self.key(Some(&header.kid), now).await?;
        let key = key.context("signed with an unknown key")?;
        let signature = Signature::from_slice(&URL_SAFE_NO_PAD.decode(signature)?).ok();
        let signature = signature.context("a signature of another length")?;
        let is_signed = key.verify_strict(signed.as_bytes(), &signature).is_ok();
        ensure!(is_signed, "signed by somebody else");
        let claims: Claims = part(claims)?;
        ensure!(claims.iss == self.address, "from another portal");
        ensure!(claims.aud == self.own, "meant for another server");
        ensure!(claims.service == SERVICE.name, "of another service");
        ensure!(claims.state == state, "from another visit");
        ensure!(
            claims.challenge == challenge_of(state, secret),
            "not begun here"
        );
        let now = now / 1000;
        ensure!(claims.exp + SKEW_S >= now, "too old");
        ensure!(claims.iat - SKEW_S <= now, "from the future");
        let is_id =
            (1..=20).contains(&claims.sub.len()) && claims.sub.bytes().all(|b| b.is_ascii_digit());
        ensure!(is_id, "it does not say who");
        let short = |text: &str| text.chars().take(MAX_NAME_CHARS).collect();
        Ok(Proven {
            username: short(&claims.username),
            display_name: claims.name.as_deref().map(short),
            external_id: claims.sub,
            avatar_hash: None,
        })
    }
}

pub(super) fn routes() -> Router<AppState> {
    Router::new().route("/links/portal/callback", get(callback))
}

#[derive(Deserialize)]
struct ProofQuery {
    proof: Option<String>,
    state: Option<String>,
    error: Option<String>,
}

async fn callback(
    State(state): State<AppState>,
    parts: Parts,
    portal: Option<Extension<PortalLinks>>,
    Query(query): Query<ProofQuery>,
) -> Result<Response, ApiError> {
    enforce(&state, &parts, None, Class::InviteCheck)?;
    let secret = state.store.link_portal_key().await?;
    let prove = portal.map(|Extension(portal)| {
        move |proof: String, link_state: String| async move {
            let portal = portal.inner;
            portal.prove(&proof, &link_state, &secret, now_ms()).await
        }
    });
    let service = Service {
        longest_code: LONGEST_PROOF,
        ..SERVICE
    };
    let query = CallbackQuery {
        code: query.proof,
        state: query.state,
        error: query.error,
    };
    link_proof::arrive(&state, &parts, service, query, prove).await
}

#[cfg(test)]
#[path = "portal_link_tests.rs"]
mod tests;
