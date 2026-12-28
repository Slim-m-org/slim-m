// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The WebSocket surface: connect, authenticate, negotiate, and fan out events.
//!
//! A client connects to `/ws`, then sends a `hello` frame carrying a single-use
//! connect ticket (minted over REST from its session) and the protocol version
//! it speaks. The server redeems the ticket, confirms the version, and replies
//! with its own `hello`. From then on the connection is a one-way fan-out of
//! events the user is allowed to see, plus a `ping`/`pong` keepalive.
//!
//! Delivery is authorized per event: a `message.created` reaches a connection
//! only if that user can view the channel it happened in, so the socket never
//! leaks a channel the caller could not read over REST. If the connection falls
//! behind the durable broadcast buffer it is closed and the client resyncs
//! over REST; falling behind the ephemeral one (cursors, stroke previews)
//! never closes anything, see `crate::hub`'s own doc comment.
//!
//! Inbound, a connection is closed when it sends nothing for
//! [`crate::hub::Hub::liveness_deadline`], since a peer that vanished without a
//! FIN would otherwise hold its slot and presence for minutes, and when it
//! sends faster than `frame_budget` allows.

use std::time::{Duration, Instant};

use axum::Router;
use axum::extract::State;
use axum::extract::ws::{Message, WebSocket, WebSocketUpgrade};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use futures_util::stream::{SplitSink, SplitStream};
use futures_util::{SinkExt, StreamExt};
use tokio::sync::OwnedSemaphorePermit;
use tokio::sync::broadcast::error::RecvError;

use super::AppState;
use super::PROTOCOL_VERSION;
use super::canvas::{CanvasCommentDto, CanvasObjectDto};
use super::channels::ChannelDto;
use super::messages::{AttachmentDto, MessageDto};
use super::read_only;
use crate::hub::{Event, PendingGuard};
use crate::ratelimit::Class;
use crate::serve::MaybeStopping;
use crate::sleep::{parking, work};
use authorization::{Authorization, authorize};
use client_frames::ClientFrame;
use frame_budget::{FrameBudget, Verdict};
use frames::ServerFrame;
use opening::How;
use parked::{DoorFrame, FromDoor};
use pending_key::PendingKey;
use permission_cache::PermissionCache;

mod account_frames;
mod authorization;
mod authorization_bits;
pub(crate) mod bridge;
mod call_key_frames;
mod call_mark_frames;
mod canvas_frames;
mod canvas_gate;
mod canvas_surface;
mod canvas_watch;
mod canvas_wire;
mod channel_frames;
mod channel_scope;
mod client_frames;
mod deployment_frames;
mod ephemeral_frames;
mod frame_budget;
mod frames;
mod goodbye;
mod interaction_click_frame;
mod interaction_frames;
mod message_frames;
mod opening;
pub(crate) mod parked;
mod pending_key;
mod permission_cache;
mod signals;
mod signals_canvas;
mod signals_screen_annotation;
mod spoken_confirm_frame;
mod tally_frames;

/// How long a single send may block before the peer is treated as dead. Without
/// this a peer that completes the handshake and then stops reading could wedge
/// its connection task indefinitely.
const WRITE_TIMEOUT: Duration = Duration::from_secs(10);

/// Legitimate frames are tiny JSON; cap message and frame size well below the
/// library defaults so a client cannot force a large buffer.
const MAX_FRAME_BYTES: usize = 4 * 1024;

type Sink = SplitSink<WebSocket, Message>;
type Stream = SplitStream<WebSocket>;
type Held = (OwnedSemaphorePermit, FromDoor, MaybeStopping);

/// The WebSocket route, mounted by [`super::router`].
pub fn routes() -> Router<AppState> {
    Router::new().route("/ws", get(connect))
}

async fn connect(
    ws: WebSocketUpgrade,
    PendingKey(address): PendingKey,
    door: FromDoor,
    stopping: MaybeStopping,
    parts: axum::http::request::Parts,
    State(state): State<AppState>,
) -> Response {
    let is_door_itself = parked::is_door_itself(&parts);
    // Cheapest refusal first: an address that keeps presenting bad tickets never reaches the store.
    if !is_door_itself && state.limiter.exhausted(Class::HelloFailure, &address) {
        return (StatusCode::TOO_MANY_REQUESTS, "too many failed hellos").into_response();
    }
    // Checked before the connection-count slot: cheaper to refuse here than to claim and release one.
    if !state.hub.admit_memory() {
        return (
            StatusCode::SERVICE_UNAVAILABLE,
            "insufficient memory headroom",
        )
            .into_response();
    }
    // Claim a connection slot before upgrading, so a flood cannot open unbounded
    // sockets. The permit is held for the connection's whole life.
    let Some(permit) = state.hub.try_connect() else {
        return (StatusCode::SERVICE_UNAVAILABLE, "too many connections").into_response();
    };
    // Held until the hello is accepted, so one address cannot park every slot behind the auth deadline.
    let pending = match is_door_itself {
        true => state.hub.try_hold_pending_door(),
        false => state.hub.try_hold_pending(&address),
    };
    let Some(pending) = pending else {
        return (
            StatusCode::TOO_MANY_REQUESTS,
            "too many pending connections",
        )
            .into_response();
    };
    // tungstenite zero-fills its whole read buffer on every read; 128 KiB by default was most of fan-out's CPU (#2239).
    ws.max_message_size(MAX_FRAME_BYTES)
        .max_frame_size(MAX_FRAME_BYTES)
        .read_buffer_size(MAX_FRAME_BYTES)
        .on_upgrade(move |socket| serve(socket, state, (permit, door, stopping), pending))
}

// --- Connection ---

async fn serve(
    socket: WebSocket,
    state: AppState,
    (_permit, FromDoor { holds: door, any }, mut stopping): Held,
    pending: PendingGuard,
) {
    let (mut sink, mut stream) = socket.split();

    // Subscribed before the ticket is redeemed, so a revocation published during the handshake is buffered.
    let mut events = state.hub.subscribe();
    let mut ephemeral_events = state.hub.subscribe_ephemeral();

    let from = (pending.address(), door.is_some());
    let opened = tokio::select! {
        opened = opening::authenticate(&mut sink, &mut stream, &state, from) => opened,
        () = stopping.begun() => return goodbye::say(&mut sink, goodbye::STOPPING).await,
    };
    let Some(opening::Opened { ctx, how, _place }) = opened else {
        return;
    };
    drop(pending);

    // Per connection, and dropped with it; see `permission_cache`.
    let mut cache = PermissionCache::new();

    // Guarantees the matching disconnect however this function returns; see
    // `signals::PresenceGuard`.
    let presence_guard = match &how {
        How::Hello { active } => {
            signals::PresenceGuard::connect(
                state.hub.clone(),
                state.store.clone(),
                state.push.clone(),
                ctx.user_id,
                ctx.device_id,
                active.unwrap_or(true),
            )
            .await
        }
        How::TakenUp { parked, .. } => {
            signals::PresenceGuard::take_up(&state, &parked.standing).await
        }
    };
    let mut canvas_watch = canvas_watch::CanvasWatch::default();
    let watch_env = canvas_watch::WatchEnv::new(&state, &ctx, presence_guard.connection());
    if let Some(link) = &door {
        link.park_on_sleep();
    }
    let silent_for = match &how {
        How::Hello { .. } => Duration::ZERO,
        How::TakenUp { silent_for, .. } => *silent_for,
    };
    // A client that sends `active` frames reports real use; its keepalives then prove nothing.
    let (mut reports_activity, greeted) = match how {
        How::Hello { active } => {
            work::used();
            // One the door cannot hold is a visit until it ends.
            if let Some(link) = &any {
                link.used_by_somebody();
            }
            let hello = ServerFrame::Hello {
                protocol: PROTOCOL_VERSION,
                moderation_seq: state.hub.moderation_head(),
            };
            (active.is_some(), send_frame(&mut sink, &hello).await)
        }
        How::TakenUp { parked, .. } => {
            // After the subscription, so that whatever is not counted yet comes on the socket.
            let published = parked.missed(state.hub.published());
            presence_guard.go_on_viewing(parked.viewing);
            if let Some(canvases) = &parked.canvases {
                canvas_watch.declare(&watch_env, &mut cache, canvases).await;
            }
            // The last one back lets the sweeps go on.
            parked::returned(&parked.standing);
            let resumed = DoorFrame::Resumed { published };
            (
                parked.reports_activity,
                send_frame(&mut sink, &resumed).await,
            )
        }
    };
    if greeted.is_err() {
        return;
    }
    let opened = Instant::now();
    tracing::debug!(user_id = %ctx.user_id, device_id = %ctx.device_id, "ws: connected");

    let mut annotation_relay = signals_screen_annotation::AnnotationRelay::default();
    let mut budget = FrameBudget::new(Instant::now());
    let liveness = state.hub.liveness_deadline();
    let silence = tokio::time::sleep(liveness.saturating_sub(silent_for));
    tokio::pin!(silence);
    let reason = loop {
        tokio::select! {
            incoming = stream.next() => {
                silence.as_mut().reset(tokio::time::Instant::now() + liveness);
                if matches!(&incoming, Some(Ok(frame)) if !matches!(frame, Message::Close(_))) {
                    match budget.take(Instant::now()) {
                        Verdict::Allow => {}
                        Verdict::Refuse => continue,
                        Verdict::Close => break "frame budget",
                    }
                }
                match incoming {
                    Some(Ok(Message::Text(text))) => {
                        let frame = serde_json::from_str::<ClientFrame>(text.as_str());
                        if door.is_some() && frame.as_ref().is_ok_and(ClientFrame::is_use) {
                            work::used();
                        }
                        // Touch after the parse, never before: it takes the shared presence lock.
                        match frame {
                            Ok(_) if state.hub.is_read_only() && !read_only::allows_frame(text.as_str()) => {
                                if send_frame(&mut sink, &ServerFrame::Error { message: read_only::CODE.to_owned() }).await.is_err() { break "write error" }
                            }
                            Ok(ClientFrame::Active) => {
                                reports_activity = true;
                                state.hub.presence().touch(ctx.user_id);
                            }
                            Ok(ClientFrame::Ping) => {
                                canvas_watch.retry(&watch_env, &mut cache).await;
                                if !reports_activity {
                                    state.hub.presence().touch(ctx.user_id);
                                }
                                if send_frame(&mut sink, &ServerFrame::Pong).await.is_err() {
                                    break "send failed";
                                }
                            }
                            Ok(ClientFrame::Viewing { channel_ids, active }) => {
                                // Not a presence touch: the client decides `active` from real input, not this timer.
                                presence_guard.set_viewing(&channel_ids, active);
                            }
                            Ok(ClientFrame::CanvasWatch { channel_ids }) => {
                                canvas_watch.declare(&watch_env, &mut cache, &channel_ids).await;
                            }
                            Ok(ClientFrame::Typing { channel_id }) => {
                                signals::handle_typing(
                                    &state.store,
                                    &state.hub,
                                    &state.limiter,
                                    &ctx,
                                    &channel_id,
                                )
                                .await;
                            }
                            Ok(ClientFrame::CanvasCursor {
                                channel_id,
                                x,
                                y,
                                left,
                            }) => {
                                signals_canvas::handle_canvas_cursor(
                                    &state.store,
                                    &state.hub,
                                    &state.limiter,
                                    &ctx,
                                    &mut cache,
                                    &channel_id,
                                    signals_canvas::CursorAt { x, y, left },
                                )
                                .await;
                            }
                            Ok(ClientFrame::CanvasStrokePreview {
                                channel_id,
                                object_id,
                                points,
                                ended,
                                cancelled,
                                color,
                                width,
                            }) => {
                                // The raw wire size, not a re-serialization: it is what this frame actually cost to send.
                                let frame_bytes = text.as_str().len();
                                signals_canvas::handle_canvas_stroke_preview(
                                    &state.store,
                                    &state.hub,
                                    &state.limiter,
                                    &ctx,
                                    &mut cache,
                                    signals_canvas::StrokePreviewFrame {
                                        channel_id,
                                        object_id,
                                        points,
                                        ended,
                                        cancelled,
                                        color,
                                        width,
                                    },
                                    frame_bytes,
                                )
                                .await;
                            }
                            Ok(ClientFrame::CanvasObjectPreview {
                                channel_id,
                                object_id,
                                x,
                                y,
                                w,
                                h,
                                ended,
                            }) => {
                                signals_canvas::handle_canvas_object_preview(
                                    &state.store,
                                    &state.hub,
                                    &state.limiter,
                                    &ctx,
                                    &mut cache,
                                    signals_canvas::ObjectPreviewFrame {
                                        channel_id,
                                        object_id,
                                        rect: [x, y, w, h],
                                        ended,
                                    },
                                )
                                .await;
                            }
                            Ok(ClientFrame::CanvasMediaSlotPreview {
                                channel_id,
                                kind,
                                user_id,
                                x,
                                y,
                                w,
                                h,
                                ended,
                            }) => {
                                signals_canvas::handle_canvas_media_slot_preview(
                                    &state.store,
                                    &state.hub,
                                    &state.limiter,
                                    &ctx,
                                    &mut cache,
                                    signals_canvas::MediaSlotPreviewFrame {
                                        channel_id,
                                        kind,
                                        slot_user_id: user_id,
                                        rect: [x, y, w, h],
                                        ended,
                                    },
                                )
                                .await;
                            }
                            Ok(ClientFrame::CanvasScreenAnnotation(frame)) => {
                                let frame_bytes = text.as_str().len();
                                signals_screen_annotation::handle_canvas_screen_annotation(
                                    &state,
                                    &ctx,
                                    &mut cache,
                                    &mut annotation_relay,
                                    frame,
                                    frame_bytes,
                                )
                                .await;
                            }
                            Ok(ClientFrame::CanvasView {
                                channel_id,
                                x,
                                y,
                                w,
                                h,
                                summon,
                                tile,
                            }) => {
                                signals_canvas::handle_canvas_view(
                                    &state.store,
                                    &state.hub,
                                    &state.limiter,
                                    &ctx,
                                    &mut cache,
                                    signals_canvas::ViewFrame {
                                        channel_id,
                                        rect: [x, y, w, h],
                                        summon,
                                        tile,
                                    },
                                )
                                .await;
                            }
                            // A second hello or anything unparseable is not
                            // worth tearing the connection down over.
                            Ok(ClientFrame::Hello { .. }) | Err(_) => {}
                        }
                    }
                    Some(Ok(Message::Close(_))) | None => break "client closed",
                    Some(Err(_)) => break "read error",
                    // Other frames (binary, ping, pong): axum answers a
                    // protocol-level ping itself; activity only without `active`.
                    Some(Ok(_)) => {
                        if !reports_activity {
                            state.hub.presence().touch(ctx.user_id);
                        }
                    }
                }
            }
            () = &mut silence => break "silent too long",
            () = stopping.begun() => break goodbye::STOPPING,
            event = events.recv() => {
                match event {
                    // Behind everything published before it, which has gone out by now.
                    Ok(Event::Park(order)) => {
                        if door.is_none() {
                            continue;
                        }
                        let on = (order, ctx.session_id);
                        let state = parked::seal(&state.store, on, &presence_guard, &canvas_watch, reports_activity);
                        let Ok(state) = state else { break "could not be parked" };
                        if send_frame(&mut sink, &DoorFrame::Park { state }).await.is_err() {
                            break "send failed";
                        }
                        parking::left(presence_guard.standing());
                        presence_guard.leave_quietly();
                        let _ = tokio::time::timeout(WRITE_TIMEOUT, sink.close()).await;
                        return;
                    }
                    // Our own session was revoked: close the socket at once.
                    Ok(Event::SessionRevoked(session_id)) => {
                        if session_id == ctx.session_id {
                            break "session revoked";
                        }
                    }
                    Ok(Event::AccountSessionsRevoked { user_id, kept }) => {
                        if user_id == ctx.user_id && kept != Some(ctx.session_id) {
                            break "session revoked";
                        }
                    }
                    Ok(event) if interaction_frames::is_command(&event) => {}
                    Ok(event) => {
                        match authorize(&state.store, &state.hub, &state.link_previews, &ctx, &mut cache, event).await {
                            Authorization::Deliver(frame) => {
                                if send_frame(&mut sink, &frame).await.is_err() {
                                    break "send failed";
                                }
                            }
                            Authorization::Withhold => {}
                            // See `Authorization::Unknown`'s doc comment for why.
                            Authorization::Unknown => {
                                let _ = send_frame(
                                    &mut sink,
                                    &ServerFrame::Error { message: "resync".to_owned() },
                                )
                                .await;
                                break "resync: undecidable event";
                            }
                        }
                    }
                    Err(RecvError::Lagged(_)) => {
                        let _ = send_frame(
                            &mut sink,
                            &ServerFrame::Error { message: "resync".to_owned() },
                        )
                        .await;
                        break "resync: fell behind";
                    }
                    Err(RecvError::Closed) => break "hub closed",
                }
            }
            ephemeral_event = ephemeral_events.recv() => {
                match ephemeral_event {
                    Ok(event) => {
                        if !canvas_watch.admits(&event, ctx.user_id)
                            || interaction_frames::is_command(&event)
                        {
                            continue;
                        }
                        match authorize(&state.store, &state.hub, &state.link_previews, &ctx, &mut cache, event).await {
                            Authorization::Deliver(frame) => {
                                if send_frame(&mut sink, &frame).await.is_err() {
                                    break "send failed";
                                }
                            }
                            // Undecidable after the in-authorizer retry: a resync cannot replay an ephemeral frame, so it is dropped.
                            Authorization::Withhold | Authorization::Unknown => {}
                        }
                    }
                    // The whole point: falling behind here never closes the connection or resyncs.
                    Err(RecvError::Lagged(_)) => {}
                    Err(RecvError::Closed) => break "hub closed",
                }
            }
        }
    };
    match reason {
        goodbye::STOPPING => presence_guard.leave_quietly(),
        _ => drop(presence_guard),
    }
    goodbye::say(&mut sink, reason).await;
    let seconds = opened.elapsed().as_secs();
    tracing::debug!(user_id = %ctx.user_id, device_id = %ctx.device_id, reason, seconds, "ws: closed");
}

async fn send_frame(sink: &mut Sink, frame: &impl serde::Serialize) -> Result<(), ()> {
    let text = serde_json::to_string(frame).map_err(|_| ())?;
    // A send that does not complete within the deadline means the peer stopped
    // reading; treat it like any other send failure and close the connection.
    match tokio::time::timeout(WRITE_TIMEOUT, sink.send(Message::Text(text.into()))).await {
        Ok(Ok(())) => Ok(()),
        _ => Err(()),
    }
}
