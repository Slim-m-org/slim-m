// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One sign-in page for all Spaces: it asks Discord or Slack who somebody is and tells the one Space
//! that person agreed to. It stores nothing. The design is in decision 0166.

pub mod config;
mod discord;
pub mod keys;
mod limits;
mod pages;
mod pause;
mod service;
mod space;
mod tally;
mod visit;

use std::net::{IpAddr, SocketAddr};
use std::sync::Arc;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use axum::extract::rejection::{FormRejection, QueryRejection};
use axum::extract::{ConnectInfo, DefaultBodyLimit, FromRequestParts, Query, State};
use axum::http::request::Parts;
use axum::http::{HeaderMap, StatusCode, header};
use axum::response::{IntoResponse, Redirect, Response};
use axum::routing::{get, post};
use axum::{Form, Json, Router};
use serde::Deserialize;
use serde_json::json;

use config::Config;
use limits::{Caller, Limits};
use pages::words;
use pause::Pauses;
use service::{Person, Service, Services};
use slimm_slack_signin::Busy;
use space::Space;
use tally::{Tally, count};
use visit::{LIFETIME_SECONDS, Seal, Step, Visit, new_cookie};

const COOKIE: &str = "__Host-portal";
const PROOF_SECONDS: u64 = 120;
const BODY_LIMIT: usize = 8 * 1024;
const TIDY_EVERY: Duration = Duration::from_secs(10);

pub struct Portal {
    config: Config,
    services: Services,
    seal: Seal,
    limits: Limits,
    tally: Tally,
    pauses: Pauses,
}

type Shared = State<Arc<Portal>>;

fn now() -> u64 {
    let since = SystemTime::now().duration_since(UNIX_EPOCH);
    since.map_or(0, |since| since.as_secs())
}

/// Who asks, for the limits only: the peer, or what the trusted proxies say.
struct Asking(Caller);

impl FromRequestParts<Arc<Portal>> for Asking {
    type Rejection = std::convert::Infallible;

    async fn from_request_parts(
        parts: &mut Parts,
        portal: &Arc<Portal>,
    ) -> Result<Self, Self::Rejection> {
        let peer = parts.extensions.get::<ConnectInfo<SocketAddr>>();
        let told = forwarded(&parts.headers, portal.config.trusted_proxy_hops);
        let ip = told.or(peer.map(|peer| peer.0.ip()));
        Ok(Self(ip.map_or(Caller::Unknown, Caller::from)))
    }
}

fn forwarded(headers: &HeaderMap, hops: usize) -> Option<IpAddr> {
    let lines = headers.get_all("x-forwarded-for").iter();
    let said: Vec<&str> = lines
        .filter_map(|line| line.to_str().ok())
        .flat_map(|line| line.split(','))
        .collect();
    let at = said.len().checked_sub(hops)?;
    said.get(at)?.trim().parse().ok()
}

fn cookie(headers: &HeaderMap) -> Option<String> {
    let lines = headers.get_all(header::COOKIE).iter();
    lines
        .filter_map(|line| line.to_str().ok())
        .flat_map(|line| line.split(';'))
        .filter_map(|one| one.trim().split_once('='))
        .find(|(name, value)| *name == COOKIE && is_token(value, 43..=43))
        .map(|(_, value)| value.to_owned())
}

fn is_token(text: &str, length: std::ops::RangeInclusive<usize>) -> bool {
    let plain = |b: u8| b.is_ascii_alphanumeric() || b == b'-' || b == b'_';
    length.contains(&text.len()) && text.bytes().all(plain)
}

impl Portal {
    pub fn new(config: Config) -> anyhow::Result<Arc<Self>> {
        Ok(Arc::new(Self {
            services: Services::new(&config)?,
            seal: Seal::new(config.keys.visit_key()),
            limits: Limits::default(),
            tally: Tally::default(),
            config,
            pauses: Pauses::default(),
        }))
    }

    /// Forgets the callers of a minute that is over, and writes the numbers now and then.
    pub async fn tidy(&self) {
        let mut written = Instant::now();
        loop {
            tokio::time::sleep(TIDY_EVERY).await;
            self.limits.forget(now());
            if written.elapsed() >= tally::EVERY {
                written = Instant::now();
                self.tally.write();
            }
        }
    }

    /// The last numbers, when the portal stops.
    pub fn write_last_numbers(&self) {
        self.tally.write();
    }

    fn space(&self, address: &str) -> Option<Space> {
        let space = Space::parse(address, self.config.local_spaces).ok()?;
        let is_blocked = self.config.blocked.iter().any(|host| space.is_under(host));
        let here = &self.config.address;
        // Ports share a cookie, and only a test has both on one machine.
        let is_self =
            space.origin == here.origin || (space.host == here.host && !self.config.local_spaces);
        (!is_blocked && !is_self).then_some(space)
    }

    fn refused(&self) -> Response {
        count(&self.tally.refused);
        words(
            StatusCode::BAD_REQUEST,
            "This link does not work",
            "It may be too old or incomplete. Go back to slim-m and start again.",
        )
    }

    /// Said calmly: the service is off here, and the Space has another way.
    fn not_offered(&self, service: Service) -> Response {
        count(&self.tally.off);
        let label = service.label();
        words(
            StatusCode::SERVICE_UNAVAILABLE,
            &format!("{label} is not available here right now"),
            pages::OTHER_WAY,
        )
    }

    /// The page for a service that wants no questions for a while.
    fn paused(&self, service: Service) -> Option<Response> {
        let left = self.pauses.left(service, now())?;
        count(&self.tally.paused);
        let mut page = words(
            StatusCode::SERVICE_UNAVAILABLE,
            &format!("{} is busy right now", service.label()),
            &pages::try_again_in(left),
        );
        page.headers_mut().insert(header::RETRY_AFTER, left.into());
        Some(page)
    }

    /// Back at the Space without a proof.
    fn cancelled(space: &Space, visit: &Visit) -> String {
        let service = ("service", visit.service.name());
        space.answer(&[service, ("error", "cancelled"), ("state", &visit.state)])
    }

    fn limited(&self) -> Response {
        count(&self.tally.limited);
        let mut page = words(
            StatusCode::TOO_MANY_REQUESTS,
            "Too many tries",
            "Wait a minute, then start again from slim-m.",
        );
        let headers = page.headers_mut();
        headers.insert(header::RETRY_AFTER, header::HeaderValue::from_static("60"));
        page
    }

    fn proof(&self, visit: &Visit, person: &Person) -> String {
        let now = now();
        self.config.keys.sign(&json!({
            "iss": self.config.address.origin,
            "aud": visit.space,
            "service": visit.service.name(),
            "sub": person.id,
            "username": person.username,
            "name": person.name,
            "workspace": person.workspace,
            "state": visit.state,
            "challenge": visit.challenge,
            "iat": now,
            "exp": now + PROOF_SECONDS,
        }))
    }
}

/// Leaves for another address, with the same headers a page has.
fn leave(to: &str) -> Response {
    let mut response = Redirect::to(to).into_response();
    pages::guard(&mut response, "'none'", "'none'");
    response
}

#[derive(Deserialize)]
struct Start {
    service: Service,
    space: String,
    state: String,
    challenge: String,
}

async fn start(
    State(portal): Shared,
    Asking(who): Asking,
    headers: HeaderMap,
    asked: Result<Query<Start>, QueryRejection>,
) -> Response {
    if !portal.limits.allows_start(who, now()) {
        return portal.limited();
    }
    let Ok(Query(asked)) = asked else {
        return portal.refused();
    };
    let is_complete = is_token(&asked.state, 32..=128) && is_token(&asked.challenge, 43..=43);
    let Some(space) = portal.space(&asked.space).filter(|_| is_complete) else {
        return portal.refused();
    };
    let Some(address) = portal.services.address(asked.service) else {
        return portal.not_offered(asked.service);
    };
    if let Some(page) = portal.paused(asked.service) {
        return page;
    }
    count(&portal.tally.asked);
    let cookie = cookie(&headers).unwrap_or_else(new_cookie);
    let begun = (&*space.origin, &*asked.state, &*asked.challenge);
    let visit = Visit::new(asked.service, begun, &cookie, now());
    let sealed = portal.seal.close(Step::Asked, &visit);
    let cancel = Portal::cancelled(&space, &visit);
    let privacy = &portal.config.privacy_url;
    let mut page = pages::question(
        asked.service,
        &space,
        (&sealed, &cancel),
        (privacy, address),
    );
    let kept = format!(
        "{COOKIE}={cookie}; Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age={LIFETIME_SECONDS}"
    );
    if let Ok(kept) = kept.parse() {
        page.headers_mut().insert(header::SET_COOKIE, kept);
    }
    page
}

#[derive(Deserialize)]
struct Go {
    visit: String,
}

/// The tap. Only the page of this browser has the value it needs.
async fn go(
    State(portal): Shared,
    Asking(who): Asking,
    headers: HeaderMap,
    asked: Result<Form<Go>, FormRejection>,
) -> Response {
    if !portal.limits.allows_answer(who, now()) {
        return portal.limited();
    }
    let (Ok(Form(asked)), Some(cookie)) = (asked, cookie(&headers)) else {
        return portal.refused();
    };
    let opened = portal.seal.open(Step::Asked, &asked.visit, &cookie, now());
    let Some(visit) = opened else {
        return portal.refused();
    };
    if let Some(page) = portal.paused(visit.service) {
        return page;
    }
    let state = portal.seal.close(Step::Away, &visit);
    match portal.services.sign_in(visit.service, &state) {
        Some(address) => leave(&address),
        None => portal.not_offered(visit.service),
    }
}

#[derive(Deserialize)]
struct Back {
    code: Option<String>,
    state: String,
    error: Option<String>,
}

async fn callback(
    State(portal): Shared,
    Asking(who): Asking,
    headers: HeaderMap,
    asked: Result<Query<Back>, QueryRejection>,
) -> Response {
    if !portal.limits.allows_answer(who, now()) {
        return portal.limited();
    }
    let (Ok(Query(asked)), Some(cookie)) = (asked, cookie(&headers)) else {
        return portal.refused();
    };
    let opened = portal.seal.open(Step::Away, &asked.state, &cookie, now());
    let found = opened.and_then(|visit| Some((portal.space(&visit.space)?, visit)));
    let Some((space, visit)) = found else {
        return portal.refused();
    };
    if asked.error.is_some() {
        count(&portal.tally.cancelled);
        return leave(&Portal::cancelled(&space, &visit));
    }
    let Some(code) = asked.code.filter(|code| (1..=256).contains(&code.len())) else {
        return portal.refused();
    };
    if let Some(page) = portal.paused(visit.service) {
        return page;
    }
    let came = (&*code, &*asked.state);
    match portal.services.person(visit.service, came, now()).await {
        Ok(person) => {
            count(&portal.tally.proven);
            let proof = portal.proof(&visit, &person);
            pages::back(&space, &visit, &proof)
        }
        Err(error) => {
            count(&portal.tally.failed);
            let service = visit.service.name();
            tracing::warn!(%error, service, "no answer to who somebody is");
            if let Some(busy) = error.downcast_ref::<Busy>() {
                portal.pauses.begin(visit.service, *busy, now());
            }
            if let Some(page) = portal.paused(visit.service) {
                return page;
            }
            words(
                StatusCode::BAD_GATEWAY,
                &format!("{} did not say who you are", visit.service.label()),
                pages::OTHER_WAY,
            )
        }
    }
}

async fn published(State(portal): Shared) -> Response {
    let mut published = portal.config.keys.published();
    published["services"] = json!(portal.services.offered());
    // A key that was taken away must not live on in a cache.
    ([(header::CACHE_CONTROL, "no-store")], Json(published)).into_response()
}

async fn front() -> Response {
    words(StatusCode::OK, "Nothing to do here", pages::ABOUT)
}

pub fn router(portal: Arc<Portal>) -> Router {
    Router::new()
        .route("/", get(front))
        .route("/start", get(start))
        .route("/go", post(go))
        .route("/callback", get(callback))
        .route("/.well-known/jwks.json", get(published))
        .route("/healthz", get(async || "ok"))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
        .with_state(portal)
}
