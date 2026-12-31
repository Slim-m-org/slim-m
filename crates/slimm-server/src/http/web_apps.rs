// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A module's web app (decision 0149): the list a channel offers, the session that hands a page
//! its one-use ticket, and the page itself under its sandbox policy.

use axum::Router;
use axum::extract::ws::WebSocketUpgrade;
use axum::extract::{ConnectInfo, DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::response::IntoResponse;
use axum::response::Response;
use axum::routing::{get, post};
use serde::Serialize;

use super::AppState;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json, READ, RateLimited, WRITE, limit_key};
use super::participant::Participant;
use super::web_relay::{self, Grant};
use crate::arrange::Arrange as _;
use crate::ids::UserId;
use crate::ratelimit::Class;
use crate::store::now_ms;

mod cache;
mod page;

pub(super) use cache::PageCache;

const BODY_LIMIT: usize = 256;
const SOCKET_PATH: &str = "/web-apps/socket";

pub(super) fn routes() -> Router<AppState> {
    Router::new()
        .route("/channels/{channel_id}/web-apps", get(list))
        .route(
            "/channels/{channel_id}/web-apps/{module_id}/sessions",
            post(open_session),
        )
        .route("/web-apps/{module_id}/{sha256}", get(page))
        .route("/web-apps/socket", get(socket))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Serialize)]
struct WebAppDto {
    module_id: String,
    title: String,
    max_players: u32,
    playing: u32,
    players: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    started_at: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    last_ended_at: Option<i64>,
}

#[derive(Serialize)]
struct WebAppsDto {
    apps: Vec<WebAppDto>,
}

async fn list(
    State(state): State<AppState>,
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    Path(channel): Path<String>,
) -> Result<Json<WebAppsDto>, ApiError> {
    let channel = web_relay::channel(&state, ctx.user_id, &channel).await?;
    let apps = state.store.list_module_web_apps().await?;
    let rooms = state.dock.web_relay().sessions_in(channel);
    let seated: Vec<UserId> = rooms
        .values()
        .flat_map(|r| r.players.iter().copied())
        .collect();
    let visibilities = state.store.presence_visibility_many(&seated).await?;
    let hidden = |id: &UserId| {
        *id != ctx.user_id && visibilities.get(id) == Some(&crate::presence::Visibility::Hidden)
    };
    let mut out = Vec::new();
    for module in state.store.list_installed_modules().await? {
        let Some(app) = apps.get(&module.id) else {
            continue;
        };
        if !module.enabled || !web_relay::approved(&module) {
            continue;
        }
        if !web_relay::may_play(&state, ctx.user_id, &module.id, app).await? {
            continue;
        }
        let room = rooms.get(&module.id);
        let players: Vec<String> = room
            .map(|r| {
                let shown = r.players.iter().filter(|id| !hidden(id));
                shown.map(ToString::to_string).collect()
            })
            .unwrap_or_default();
        let only_hidden = players.is_empty() && room.is_some_and(|r| !r.players.is_empty());
        out.push(WebAppDto {
            playing: u32::try_from(players.len()).unwrap_or(u32::MAX),
            started_at: room.and_then(|r| r.started_at_ms).filter(|_| !only_hidden),
            last_ended_at: room.and_then(|r| r.last_ended_at_ms),
            players,
            module_id: module.id,
            title: app.title.clone(),
            max_players: app.max_players,
        });
    }
    out.arrange_by(|a, b| {
        a.title
            .cmp(&b.title)
            .then_with(|| a.module_id.cmp(&b.module_id))
    });
    Ok(Json(WebAppsDto { apps: out }))
}

#[derive(Serialize)]
struct SessionDto {
    page_path: String,
    socket_path: &'static str,
    ticket: String,
    expires_at_ms: i64,
}

async fn open_session(
    State(state): State<AppState>,
    Participant(ctx): Participant<WRITE>,
    Path((channel, module_id)): Path<(String, String)>,
) -> Result<Json<SessionDto>, ApiError> {
    super::dock::validate_module_id(&module_id)?;
    let channel = web_relay::channel(&state, ctx.user_id, &channel).await?;
    let open = web_relay::open(&state, ctx.user_id, channel, &module_id).await?;
    let grant = Grant {
        user: ctx.user_id,
        session: ctx.session_id,
        channel,
        module_id: module_id.clone(),
    };
    let (ticket, expires_at_ms) = state
        .dock
        .web_relay()
        .mint_ticket(grant, now_ms())
        .ok_or(ApiError::Unavailable)?;
    Ok(Json(SessionDto {
        page_path: format!("/web-apps/{module_id}/{}", open.sha256),
        socket_path: SOCKET_PATH,
        ticket,
        expires_at_ms,
    }))
}

fn is_sha256(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

/// Page bodies one address may have open at once; a slow reader holds one until it is read out.
const MAX_OPEN_PAGES: usize = 8;
/// Seconds a refused address waits; a slot frees as soon as any open body ends.
const RETRY_AFTER_SECONDS: u64 = 2;

/// The page, for a web view that holds no token: only the stored build of an enabled, approved module.
async fn page(
    _limited: RateLimited<READ>,
    State(state): State<AppState>,
    parts: Parts,
    Path((module_id, sha256)): Path<(String, String)>,
) -> Result<Response, ApiError> {
    const MISSING: ApiError = ApiError::NotFound("no such web app");
    super::dock::validate_module_id(&module_id).map_err(|_| MISSING)?;
    if !is_sha256(&sha256) {
        return Err(MISSING);
    }
    let peer = parts
        .extensions
        .get::<ConnectInfo<std::net::SocketAddr>>()
        .map(|ConnectInfo(addr)| *addr);
    let origin = page::socket_origin(&parts.headers, peer, &state.limiter)
        .ok_or(ApiError::BadRequest("the Host header is not a plain host"))?;
    let playable = state
        .store
        .installed_module(&module_id)
        .await?
        .is_some_and(|m| m.enabled && web_relay::approved(&m));
    let current = state.store.module_web_app(&module_id).await?;
    if !playable || current.is_none_or(|app| app.sha256 != sha256) {
        return Err(MISSING);
    }
    let address = limit_key(&parts, None, &state.limiter);
    let slot = state
        .limiter
        .open_stream(&format!("web-page:{address}"), MAX_OPEN_PAGES)
        .ok_or(ApiError::RateLimited {
            retry_after_seconds: RETRY_AFTER_SECONDS,
        })?;
    let bytes = state
        .dock
        .web_pages()
        .get(
            &module_id,
            &sha256,
            state.store.module_web_page(&module_id, &sha256),
        )
        .await?
        .ok_or(MISSING)?;
    Ok(super::download_slots::hold_until_sent(
        slot,
        page::respond(bytes, &origin),
    ))
}

/// The relay's socket; an address that keeps presenting bad tickets is turned away before the upgrade.
async fn socket(parts: Parts, ws: WebSocketUpgrade, State(state): State<AppState>) -> Response {
    let address = limit_key(&parts, None, &state.limiter);
    if state.limiter.exhausted(Class::WebAppHelloFailure, &address) {
        return (StatusCode::TOO_MANY_REQUESTS, "too many failed hellos").into_response();
    }
    web_relay::upgrade(ws, state, address)
}
