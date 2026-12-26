// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot's voice connection. This server says hello and checks the token; the bridge does the
//! rest, and what the two say to each other only passes through.

use std::sync::Arc;
use std::sync::atomic::Ordering;
use std::time::Duration;

use axum::Router;
use axum::extract::ws::{CloseFrame, Message, WebSocket};
use axum::extract::{Request, State, WebSocketUpgrade};
use axum::http::header::UPGRADE;
use axum::http::request::Parts;
use axum::http::{StatusCode, Uri};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use futures_util::{SinkExt, StreamExt};
use serde_json::{Value, json};
use tokio::time::Instant;
use ws_client::tungstenite::Message as Passed;

use super::bridge;
use super::{Call, Phase};
use crate::discord::Discord;
use crate::http::ws::bridge::address;
use crate::hub::PendingGuard;
use crate::ratelimit::Class;

/// Far above what any library sends without end-to-end encryption.
const MAX_FRAME: usize = 16 * 1024;
const HEARTBEAT_MS: u64 = 13_750;
const VERSION: u8 = 8;
/// How long the bridge may take to know a call that was just made.
const FOR_BRIDGE: Duration = Duration::from_secs(8);
/// Frames a bot may send before it identified; a library sends at most a heartbeat.
const BEFORE: usize = 3;
const FRAMES_A_MINUTE: u32 = 240;
/// Connections one call may open. A bot that needs more asks for the call anew.
const ATTEMPTS: u32 = 32;
const WRITE_TIME: Duration = Duration::from_secs(10);

const IDENTIFY: u64 = 0;
const HEARTBEAT: u64 = 3;
const RESUME: u64 = 7;
const HELLO: u64 = 8;

/// Discord's voice close codes, with its own words.
type Close = (u16, &'static str);
const BAD_PAYLOAD: Close = (4002, "Failed to decode payload.");
const NOT_AUTHENTICATED: Close = (4003, "Not authenticated.");
const FAILED: Close = (4004, "Authentication failed.");
const NO_SESSION: Close = (4006, "Session is no longer valid.");
const TIMEOUT: Close = (4009, "Session timeout.");
/// The bridge is gone. The bot waits for the address of another, as after a move.
const LOST: Close = (4014, "Disconnected.");
const LIMITED: Close = (4021, "Rate limited.");

pub(crate) fn router(discord: &Discord) -> Router {
    Router::new()
        .route("/gateway/voice", get(open))
        .route("/gateway/voice/", get(open))
        .with_state(discord.clone())
}

/// A program that was given `host:port` opens its voice connection at `/`, where the front page
/// is. Only a WebSocket upgrade that names a voice version is one; it goes on as
/// `/gateway/voice`.
pub(crate) fn from_root(request: &mut Request) {
    let uri = request.uri();
    let upgrade = request.headers().get(UPGRADE);
    let is_websocket = upgrade.is_some_and(|to| to.as_bytes().eq_ignore_ascii_case(b"websocket"));
    let Some(query) = uri.query() else { return };
    if uri.path() != "/" || !is_websocket || !query.split('&').any(|part| part.starts_with("v=")) {
        return;
    }
    if let Ok(voice) = Uri::try_from(format!("/gateway/voice?{query}")) {
        *request.uri_mut() = voice;
    }
}

async fn open(State(discord): State<Discord>, parts: Parts, upgrade: WebSocketUpgrade) -> Response {
    if discord.app.voice.bridge().is_none() {
        return StatusCode::NOT_FOUND.into_response();
    }
    let hub = &discord.app.hub;
    let address = address(&parts, &discord.app);
    if discord.app.limiter.exhausted(Class::HelloFailure, &address) {
        return StatusCode::TOO_MANY_REQUESTS.into_response();
    }
    if !hub.admit_memory() {
        return StatusCode::SERVICE_UNAVAILABLE.into_response();
    }
    let Some(pending) = hub.try_hold_pending_bot(&address) else {
        return StatusCode::TOO_MANY_REQUESTS.into_response();
    };
    upgrade
        .max_message_size(MAX_FRAME)
        .max_frame_size(MAX_FRAME)
        .read_buffer_size(4 * 1024)
        .on_upgrade(move |socket| serve(socket, discord, address, pending))
}

async fn serve(mut socket: WebSocket, discord: Discord, address: String, pending: PendingGuard) {
    let known = greet(&mut socket, &discord, &address).await;
    drop(pending);
    let end = match known {
        Ok((call, first)) => {
            call.connections.fetch_add(1, Ordering::Relaxed);
            let end = pass(&mut socket, &discord, &call, first).await;
            call.connections.fetch_sub(1, Ordering::Relaxed);
            end
        }
        Err(end) => end,
    };
    if let Some((code, reason)) = end {
        let close = CloseFrame {
            code,
            reason: reason.into(),
        };
        let _ = tokio::time::timeout(WRITE_TIME, socket.send(Message::Close(Some(close)))).await;
    }
}

/// How a connection ends: with a code for the bot, or without one when it is gone.
type End = Option<(u16, String)>;

fn because((code, reason): Close) -> End {
    Some((code, reason.to_owned()))
}

/// Says hello and waits for a token. Returns the call it opens, and the frames so far.
async fn greet(
    socket: &mut WebSocket,
    discord: &Discord,
    address: &str,
) -> Result<(Arc<Call>, Vec<String>), End> {
    let hello = json!({"op": HELLO, "d": {"v": VERSION, "heartbeat_interval": HEARTBEAT_MS}});
    let sent = socket.send(Message::Text(hello.to_string().into())).await;
    sent.map_err(|_| None)?;
    let deadline = Instant::now() + discord.app.hub.bot_auth_deadline();
    let refuse = |close| {
        discord.app.limiter.check(Class::HelloFailure, address);
        Err(because(close))
    };
    let mut first = Vec::new();
    loop {
        let Ok(next) = tokio::time::timeout_at(deadline, socket.recv()).await else {
            return refuse(TIMEOUT);
        };
        let text = match next {
            Some(Ok(Message::Text(text))) => text.as_str().to_owned(),
            Some(Ok(Message::Ping(_) | Message::Pong(_))) => continue,
            Some(Ok(Message::Binary(_))) => return refuse(BAD_PAYLOAD),
            Some(Ok(Message::Close(_)) | Err(_)) | None => return Err(None),
        };
        let Ok(frame) = serde_json::from_str::<Value>(&text) else {
            return refuse(BAD_PAYLOAD);
        };
        first.push(text);
        match frame["op"].as_u64() {
            Some(HEARTBEAT) if first.len() <= BEFORE => {}
            Some(op @ (IDENTIFY | RESUME)) => {
                let token = frame["d"]["token"].as_str().unwrap_or_default();
                let Some(call) = discord.calls.by_token(token) else {
                    return refuse(if op == RESUME { NO_SESSION } else { FAILED });
                };
                if call.attempts.fetch_add(1, Ordering::Relaxed) >= ATTEMPTS {
                    return Err(because(LIMITED));
                }
                return Ok((call, first));
            }
            _ => return refuse(NOT_AUTHENTICATED),
        }
    }
}

/// Passes frames both ways until one side ends.
async fn pass(socket: &mut WebSocket, discord: &Discord, call: &Call, first: Vec<String>) -> End {
    let Some(settings) = discord.app.voice.bridge().cloned() else {
        return because(NO_SESSION);
    };
    let Some(_slot) = discord.app.hub.try_connect() else {
        return because(NO_SESSION);
    };
    let mut phase = call.phase.subscribe();
    let known = phase.wait_for(|phase| *phase != Phase::Starting);
    match tokio::time::timeout(FOR_BRIDGE, known).await {
        Ok(Ok(phase)) if *phase == Phase::Up => {}
        _ => return because(NO_SESSION),
    }
    let mut bridge = match bridge::connect(&settings, "/v1/voice", Some(&call.token())).await {
        Ok(bridge) => bridge,
        Err(error) => {
            tracing::warn!(%error, "the voice bridge took no connection for a bot");
            return because(NO_SESSION);
        }
    };
    for text in first {
        bridge.send(Passed::text(text)).await.ok()?;
    }
    let mut minute = (Instant::now(), 0);
    loop {
        tokio::select! {
            frame = socket.recv() => {
                let text = match frame {
                    Some(Ok(Message::Text(text))) => text,
                    Some(Ok(Message::Close(_)) | Err(_)) | None => return None,
                    // Only end-to-end encryption uses binary frames, and there is none.
                    Some(Ok(_)) => continue,
                };
                if minute.0.elapsed() > Duration::from_secs(60) {
                    minute = (Instant::now(), 0);
                }
                minute.1 += 1;
                if minute.1 > FRAMES_A_MINUTE {
                    return because(LIMITED);
                }
                let sent = bridge.send(Passed::text(text.as_str()));
                if !matches!(tokio::time::timeout(WRITE_TIME, sent).await, Ok(Ok(()))) {
                    return because(LOST);
                }
            }
            frame = bridge.next() => match frame {
                Some(Ok(Passed::Text(text))) => {
                    let sent = socket.send(Message::Text(text.as_str().into()));
                    if !matches!(tokio::time::timeout(WRITE_TIME, sent).await, Ok(Ok(()))) {
                        return None;
                    }
                }
                Some(Ok(Passed::Close(Some(said)))) => {
                    return Some((said.code.into(), said.reason.as_str().to_owned()));
                }
                Some(Ok(Passed::Close(None)) | Err(_)) | None => return because(LOST),
                Some(Ok(_)) => {}
            },
        }
    }
}
