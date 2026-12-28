// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! This server's own API, called from inside the process as one bot.

use std::sync::Arc;

use axum::Router;
use axum::body::{Body, Bytes};
use axum::http::header::CONTENT_TYPE;
use axum::http::{Method, Request, StatusCode};
use axum::response::Response;
use serde::Serialize;
use serde::de::DeserializeOwned;
use serde_json::Value;
use tower::ServiceExt;

use super::Discord;
use super::fault::Fault;
use crate::http::in_process::{ActingAs, Meter, Moving, Payer, SentAs};
use crate::ids::UserId;
use crate::ratelimit::Class;
use crate::store::SessionContext;

pub(crate) mod dto;

/// The largest reply read back; a page of a hundred full messages is far below it.
const MAX_REPLY_BYTES: usize = 32 * 1024 * 1024;

/// A bot's handle on the native routes.
#[derive(Clone)]
pub(crate) struct Native {
    router: Router,
    as_bot: ActingAs,
    /// The same bot, looking something up for this server and not for itself.
    lookups: Arc<Meter>,
    sent_as: SentAs,
    moving: Option<Moving>,
}

/// A native route's answer other than success.
#[derive(Debug)]
pub(crate) struct Refusal {
    pub(crate) status: StatusCode,
    pub(crate) error: String,
    pub(crate) code: Option<String>,
    pub(crate) retry_after_seconds: Option<i64>,
}

impl std::fmt::Display for Refusal {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}: {}", self.status, self.error)
    }
}

impl std::error::Error for Refusal {}

impl Refusal {
    fn internal(error: impl std::fmt::Display) -> Self {
        Self {
            status: StatusCode::INTERNAL_SERVER_ERROR,
            error: error.to_string(),
            code: None,
            retry_after_seconds: None,
        }
    }

    fn read(status: StatusCode, body: &[u8]) -> Self {
        let body: Value = serde_json::from_slice(body).unwrap_or_default();
        let text = |field: &str| body[field].as_str().map(str::to_owned);
        Self {
            status,
            error: text("error").unwrap_or_default(),
            code: text("code"),
            retry_after_seconds: body["retry_after_seconds"].as_i64(),
        }
    }
}

impl Native {
    pub(crate) fn new(router: Router, ctx: SessionContext, meter: Arc<Meter>) -> Self {
        let payer = Payer::Account(ctx.user_id);
        Self {
            router,
            as_bot: ActingAs { ctx, payer, meter },
            lookups: Arc::new(Meter::free()),
            sent_as: SentAs::default(),
            moving: None,
        }
    }

    /// The same bot, spending what `payer` has.
    pub(crate) fn paid_by(mut self, payer: Payer) -> Self {
        self.as_bot.payer = payer;
        self
    }

    pub(crate) fn ctx(&self) -> &SessionContext {
        &self.as_bot.ctx
    }

    pub(crate) fn meter(&self) -> &Meter {
        &self.as_bot.meter
    }

    /// Pays for an answer that comes from no native route.
    pub(crate) fn charge(&self, discord: &Discord, class: Class) -> Result<(), Fault> {
        self.charge_many(discord, class, 1)
    }

    /// Pays for `count` of them at once, or for none.
    pub(crate) fn charge_many(
        &self,
        discord: &Discord,
        class: Class,
        count: usize,
    ) -> Result<(), Fault> {
        self.meter().note(class);
        discord.charge_many(self.as_bot.payer, class, count)
    }

    /// Charges a slower budget beside the one that was just charged. The headers go on telling of
    /// that one, since a library sends as fast as they allow.
    pub(crate) fn charge_beside(&self, discord: &Discord, class: Class) -> Result<(), Fault> {
        discord.charge(self.as_bot.payer, class)
    }

    /// The same routes and checks without a charge, for what a translation has to look up.
    pub(crate) fn lookup(&self) -> Self {
        let mut free = self.clone();
        free.as_bot.meter = self.lookups.clone();
        free
    }

    /// The same bot, whose messages show `name` in place of its own.
    pub(crate) fn under(&self, name: String, picture: Option<String>) -> Self {
        let mut under = self.clone();
        under.sent_as.name = Some(name);
        under.sent_as.picture = picture;
        under
    }

    /// The same bot, whose messages never show a preview of a link.
    pub(crate) fn hiding_previews(&self, hides: bool) -> Self {
        let mut hiding = self.clone();
        hiding.sent_as.hides_previews = hides;
        hiding
    }

    /// The same bot, whose messages mention nobody.
    pub(crate) fn silenced(&self, is_silent: bool) -> Self {
        let mut silenced = self.clone();
        silenced.sent_as.is_silent = is_silent;
        silenced
    }

    /// The same bot, whose message lets `people` into the private thread it is posted in.
    pub(crate) fn mentioning(&self, people: Vec<UserId>) -> Self {
        let mut mentioning = self.clone();
        mentioning.sent_as.mentioned = people;
        mentioning
    }

    /// The same bot, whose request for an order names only what moves.
    pub(crate) fn moving(&self, moving: Moving) -> Self {
        Self {
            moving: Some(moving),
            ..self.clone()
        }
    }

    pub(crate) async fn get<T: DeserializeOwned>(&self, path: &str) -> Result<T, Refusal> {
        self.json(Method::GET, path, None::<&()>).await
    }

    pub(crate) async fn post<T: DeserializeOwned>(
        &self,
        path: &str,
        body: &impl Serialize,
    ) -> Result<T, Refusal> {
        self.json(Method::POST, path, Some(body)).await
    }

    /// Any method with a JSON body and a JSON reply.
    pub(crate) async fn json<T: DeserializeOwned>(
        &self,
        method: Method,
        path: &str,
        body: Option<&impl Serialize>,
    ) -> Result<T, Refusal> {
        let reply = self.send(method, path, body).await?;
        serde_json::from_slice(&reply).map_err(Refusal::internal)
    }

    /// Any method, when the reply does not matter.
    pub(crate) async fn done(
        &self,
        method: Method,
        path: &str,
        body: Option<&impl Serialize>,
    ) -> Result<(), Refusal> {
        self.send(method, path, body).await.map(drop)
    }

    async fn send(
        &self,
        method: Method,
        path: &str,
        body: Option<&impl Serialize>,
    ) -> Result<Bytes, Refusal> {
        let body = match body {
            Some(body) => Body::from(serde_json::to_vec(body).map_err(Refusal::internal)?),
            None => Body::empty(),
        };
        let request = Request::builder()
            .method(method)
            .uri(path)
            .header(CONTENT_TYPE, "application/json")
            .body(body)
            .map_err(Refusal::internal)?;
        self.raw(request).await
    }

    /// The route's own response, body unread.
    pub(crate) async fn respond(&self, mut request: Request<Body>) -> Response {
        request.extensions_mut().insert(self.as_bot.clone());
        request.extensions_mut().insert(self.sent_as.clone());
        if let Some(moving) = &self.moving {
            request.extensions_mut().insert(moving.clone());
        }
        let Ok(reply) = self.router.clone().oneshot(request).await;
        reply
    }

    /// Any request at all, such as an upload that streams its body.
    pub(crate) async fn raw(&self, request: Request<Body>) -> Result<Bytes, Refusal> {
        read(self.respond(request).await).await
    }
}

async fn read(reply: Response) -> Result<Bytes, Refusal> {
    let status = reply.status();
    let body = axum::body::to_bytes(reply.into_body(), MAX_REPLY_BYTES)
        .await
        .map_err(Refusal::internal)?;
    match status.is_success() {
        true => Ok(body),
        false => Err(Refusal::read(status, &body)),
    }
}

/// A request to a native route that nobody has to be signed in for.
pub(crate) async fn ask(router: Router, request: Request<Body>) -> Result<Bytes, Refusal> {
    let Ok(reply) = router.oneshot(request).await;
    read(reply).await
}

/// One path segment, escaped.
pub(crate) fn segment(text: &str) -> String {
    url::form_urlencoded::byte_serialize(text.as_bytes())
        .collect::<String>()
        .replace('+', "%20")
}
