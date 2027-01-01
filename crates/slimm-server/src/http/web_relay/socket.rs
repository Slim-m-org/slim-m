// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The socket a page talks to (decision 0149): one connection, one hello, then frames both ways
//! until it ends, is taken over, loses its access or runs out of patience.

use std::sync::Arc;
use std::time::{Duration, Instant};

use axum::extract::ws::{CloseFrame, Message, WebSocket, WebSocketUpgrade};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use futures_util::stream::{SplitSink, SplitStream};
use futures_util::{SinkExt, StreamExt};
use tokio::time::{interval_at, sleep, timeout};

use super::access::{self, Denied};
use super::bucket::Bucket;
use super::data;
use super::frames::{self, ClientFrame, MAX_FRAME_BYTES, Opening};
use super::pending::PendingGuard;
use super::registry::{Handle, Permit, Relay, Seated, Who};
use super::saves;
use super::tickets::Grant;
use super::timing::Timing;
use crate::http::{AppState, module_caller};
use crate::ratelimit::Class;
use crate::store::now_ms;

/// What the transport may buffer; a frame between this and [`MAX_FRAME_BYTES`] is refused by name.
const TRANSPORT_CAP: usize = 8 * 1024;
/// How long one write may block before the peer is treated as gone.
const WRITE_TIMEOUT: Duration = Duration::from_secs(10);
/// How long, and how many frames, what a page had still sent is read after our close.
const DRAIN_FOR: Duration = Duration::from_secs(1);
const DRAIN_FRAMES: usize = 1000;
/// The close code for a frame over the cap.
const TOO_BIG: u16 = 1009;
/// Longest peer id a `send` may name.
const MAX_TARGET_CHARS: usize = 64;

type Sink = SplitSink<WebSocket, Message>;
type Stream = SplitStream<WebSocket>;

/// Upgrades the connection, if its address has a pre-hello slot left.
pub(in crate::http) fn upgrade(ws: WebSocketUpgrade, state: AppState, address: String) -> Response {
    let Some(pending) = state.dock.web_relay().pending.hold(&address) else {
        return (
            StatusCode::TOO_MANY_REQUESTS,
            "too many pending connections",
        )
            .into_response();
    };
    ws.max_message_size(TRANSPORT_CAP)
        .max_frame_size(TRANSPORT_CAP)
        .read_buffer_size(TRANSPORT_CAP)
        .on_upgrade(move |socket| serve(socket, state, pending, address))
}

/// Why a connection ended, which decides whether its seat can be taken back.
enum End {
    /// The relay closed it and has already freed the seat.
    Kicked(&'static str),
    /// We close it with a reason and free the seat.
    Bye(&'static str),
    /// It said goodbye, or sent what no connection may.
    Leave(Option<u16>),
    /// It vanished: the seat waits for a resume.
    Drop,
}

struct Seat {
    _permit: Permit,
    at: Seated,
    handle: Handle,
    grant: Grant,
    /// Whether the page may use the shared half of the store.
    may_share: bool,
}

async fn serve(socket: WebSocket, state: AppState, pending: PendingGuard, address: String) {
    let relay = Arc::clone(state.dock.web_relay());
    let timing = relay.timing();
    let (mut sink, mut stream) = socket.split();
    let seat = seat_for(&mut sink, &mut stream, &state, &relay, (&address, timing)).await;
    drop(pending);
    let Some(seat) = seat else {
        return;
    };
    let serial = seat.handle.serial;
    let end = run(
        (&mut sink, &mut stream),
        (&state, &relay),
        (timing, seat.handle, &seat.at, &seat.grant, seat.may_share),
    )
    .await;
    finish((&mut sink, &mut stream), &relay, (&seat.at, serial), end).await;
}

async fn refuse(sink: &mut Sink, reason: &str) -> Option<Seat> {
    let _ = write(sink, Message::Text(frames::bye(reason).into())).await;
    let _ = sink.close().await;
    None
}

/// The name members see for the grant's member, and the id this module knows them by.
async fn who_is(state: &AppState, grant: &Grant) -> anyhow::Result<Who> {
    let key = state.store.module_caller_key().await?;
    Ok(Who {
        name: module_caller::caller_name(&state.store, grant.user)
            .await
            .unwrap_or_else(|| "Player".to_owned()),
        member: module_caller::module_caller_id(&key, &grant.module_id, grant.user),
    })
}

/// Reads the hello and seats the connection, or says why not and returns `None`.
async fn seat_for(
    sink: &mut Sink,
    stream: &mut Stream,
    state: &AppState,
    relay: &Arc<Relay>,
    (address, timing): (&str, Timing),
) -> Option<Seat> {
    let first = timeout(timing.hello, stream.next()).await;
    let opening = match first {
        Ok(Some(Ok(Message::Text(text)))) => frames::opening(text.as_str()),
        Err(_) => {
            state.limiter.check(Class::WebAppHelloFailure, address);
            return refuse(sink, "too_slow").await;
        }
        _ => None,
    };
    let Some(opening) = opening else {
        state.limiter.check(Class::WebAppHelloFailure, address);
        return refuse(sink, "bad_ticket").await;
    };
    let grant = match &opening {
        Opening::Ticket(ticket) => relay.tickets.redeem(ticket, now_ms()),
        Opening::Resume(token) => relay.owner_of(token).map(|o| o.grant),
    };
    let Some(grant) = grant else {
        state.limiter.check(Class::WebAppHelloFailure, address);
        return refuse(sink, "bad_ticket").await;
    };
    let open = match access::still_allowed(state, &grant).await {
        Ok(open) => open,
        Err(Denied::Gone(reason)) => return refuse(sink, reason).await,
        Err(Denied::Unknown) => return refuse(sink, "going_away").await,
    };
    let Ok(who) = who_is(state, &grant).await else {
        return refuse(sink, "going_away").await;
    };
    let Some(permit) = relay.try_connect() else {
        return refuse(sink, "going_away").await;
    };
    let (mut conn, handle) = relay.new_conn();
    conn.shared_data = open.shared_data;
    let seated = match opening {
        Opening::Ticket(_) => relay.join(&grant, who, open.max_players, conn),
        Opening::Resume(token) => relay.resume(&token, conn),
    };
    match seated {
        Ok(at) => Some(Seat {
            _permit: permit,
            at,
            handle,
            grant,
            may_share: open.shared_data,
        }),
        Err(reason) => refuse(sink, reason).await,
    }
}

async fn write(sink: &mut Sink, message: Message) -> Result<(), ()> {
    match timeout(WRITE_TIMEOUT, sink.send(message)).await {
        Ok(Ok(())) => Ok(()),
        _ => Err(()),
    }
}

async fn run(
    (sink, stream): (&mut Sink, &mut Stream),
    (state, relay): (&AppState, &Arc<Relay>),
    (timing, mut handle, at, grant, mut may_share): (Timing, Handle, &Seated, &Grant, bool),
) -> End {
    let started = tokio::time::Instant::now();
    let mut budget = Bucket::new(Instant::now());
    let mut ping = interval_at(started + timing.ping_every, timing.ping_every);
    let mut recheck = interval_at(started + timing.recheck_every, timing.recheck_every);
    let silence = sleep(timing.silent_after);
    tokio::pin!(silence);
    loop {
        tokio::select! {
            biased;
            reason = &mut handle.kicked => return End::Kicked(reason.unwrap_or("going_away")),
            queued = handle.frames.recv() => match queued {
                Some(text) => {
                    if write(sink, Message::Text(text.to_string().into())).await.is_err() {
                        return End::Drop;
                    }
                }
                None => return End::Kicked("going_away"),
            },
            incoming = stream.next() => {
                silence.as_mut().reset(tokio::time::Instant::now() + timing.silent_after);
                match incoming {
                    Some(Ok(Message::Text(text))) => {
                        if let Some(end) = take_text(sink, (state, relay), (at, handle.serial, grant, may_share), &mut budget, text.as_str()).await {
                            return end;
                        }
                    }
                    Some(Ok(Message::Close(_))) => return End::Leave(None),
                    Some(Ok(Message::Binary(_))) => {
                        if !budget.take(Instant::now()) {
                            return End::Bye("too_fast");
                        }
                    }
                    Some(Ok(_)) => {}
                    Some(Err(_)) | None => return End::Drop,
                }
            }
            _ = ping.tick() => {
                if write(sink, Message::Ping(Vec::new().into())).await.is_err() {
                    return End::Drop;
                }
            }
            _ = recheck.tick() => {
                match access::still_allowed(state, grant).await {
                    Ok(app) => may_share = app.shared_data,
                    Err(Denied::Gone(reason)) => return End::Bye(reason),
                    Err(Denied::Unknown) => {}
                }
            }
            () = &mut silence => return End::Drop,
        }
    }
}

/// One text frame from the page; `Some` ends the connection.
async fn take_text(
    sink: &mut Sink,
    (state, relay): (&AppState, &Relay),
    (at, serial, grant, may_share): (&Seated, u64, &Grant, bool),
    budget: &mut Bucket,
    text: &str,
) -> Option<End> {
    if text.len() > MAX_FRAME_BYTES {
        return Some(End::Leave(Some(TOO_BIG)));
    }
    if !budget.take(Instant::now()) {
        return Some(End::Bye("too_fast"));
    }
    match serde_json::from_str::<ClientFrame>(text) {
        Ok(ClientFrame::Send { to, d }) if to.len() <= MAX_TARGET_CHARS => {
            (!relay.send(at, serial, &to, &d)).then_some(End::Kicked("going_away"))
        }
        Ok(ClientFrame::Yield { off }) => {
            (!relay.yield_role(at, serial, off)).then_some(End::Kicked("going_away"))
        }
        Ok(ClientFrame::Ping { n }) => respond(sink, frames::pong(&n)).await,
        Ok(frame @ (ClientFrame::Load | ClientFrame::Save { .. })) => {
            let reply = match frame {
                _ if !within_budget(state, Class::WebAppSave, grant) => frames::stored(false),
                ClientFrame::Save { d } => saves::save(&state.store, grant, &d).await,
                _ => saves::load(&state.store, grant).await,
            };
            respond(sink, reply).await
        }
        Ok(ClientFrame::Store(request)) => {
            let reply = if within_budget(state, Class::WebAppStore, grant) {
                data::answer(&state.store, (grant, may_share), request).await
            } else {
                data::busy(&request)
            };
            respond(sink, reply).await
        }
        Ok(_) => None,
        Err(_) => {
            let reply = data::unreadable(text)?;
            within_budget(state, Class::WebAppStore, grant).then_some(())?;
            respond(sink, reply).await
        }
    }
}

/// Spends one request from the member's own budget, which a new connection does not refill.
fn within_budget(state: &AppState, class: Class, grant: &Grant) -> bool {
    state.limiter.check(class, &grant.user.to_string())
}

/// Sends one answer; `Some` when the peer is gone.
async fn respond(sink: &mut Sink, text: String) -> Option<End> {
    write(sink, Message::Text(text.into()))
        .await
        .is_err()
        .then_some(End::Drop)
}

async fn finish(
    (sink, stream): (&mut Sink, &mut Stream),
    relay: &Arc<Relay>,
    (at, serial): (&Seated, u64),
    end: End,
) {
    match end {
        End::Kicked(reason) => say_bye(sink, reason).await,
        End::Bye(reason) => {
            relay.leave(at, serial, reason);
            say_bye(sink, reason).await;
        }
        End::Leave(code) => {
            relay.leave(at, serial, "going_away");
            if let Some(code) = code {
                let close = Message::Close(Some(CloseFrame {
                    code,
                    reason: "too_big".into(),
                }));
                let _ = write(sink, close).await;
            }
            let _ = sink.close().await;
        }
        End::Drop => return relay.detach(at, serial),
    }
    drain(stream).await;
}

/// Closing over unread bytes resets the connection, which can lose the goodbye on its way.
async fn drain(stream: &mut Stream) {
    let rest = async {
        for _ in 0..DRAIN_FRAMES {
            if !matches!(stream.next().await, Some(Ok(_))) {
                break;
            }
        }
    };
    let _ = timeout(DRAIN_FOR, rest).await;
}

async fn say_bye(sink: &mut Sink, reason: &str) {
    let _ = write(sink, Message::Text(frames::bye(reason).into())).await;
    let _ = sink.close().await;
}
