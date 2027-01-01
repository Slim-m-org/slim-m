// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The first frame of a socket: a `hello` with a ticket, or from the front door the state of a
//! socket that an earlier server left to it.

use std::time::Duration;

use axum::extract::ws::Message;
use futures_util::StreamExt;

use super::client_frames::ClientFrame;
use super::parked::{DoorFrame, Parked};
use super::{ServerFrame, Sink, Stream, send_frame};
use crate::http::{AppState, PROTOCOL_VERSION};
use crate::hub::UserSocketGuard;
use crate::ratelimit::Class;
use crate::store::SessionContext;

/// What a `hello` says about the person at the device.
#[derive(Clone, Copy)]
pub(super) struct Greeting {
    /// Whether they are there, from a client that reports it.
    pub(super) active: Option<bool>,
    /// Whether they have another Space on their screen.
    pub(super) elsewhere: bool,
}

/// An accepted socket.
pub(super) struct Opened {
    pub(super) ctx: SessionContext,
    pub(super) how: How,
    pub(super) _place: UserSocketGuard,
}

pub(super) enum How {
    Hello(Greeting),
    TakenUp {
        parked: Box<Parked>,
        /// How long the app has been silent, as far as the door says.
        silent_for: Duration,
    },
}

/// Reads and validates the first frame; `None` when the socket was refused.
///
/// The wait for that frame is bounded, so an unauthenticated socket cannot
/// tie up a connection slot. An unsupported protocol version is rejected with a
/// clear message before the ticket is spent.
pub(super) async fn authenticate(
    sink: &mut Sink,
    stream: &mut Stream,
    state: &AppState,
    (address, is_from_door): (&str, bool),
) -> Option<Opened> {
    let opening = tokio::time::timeout(state.hub.auth_deadline(), stream.next()).await;
    let text = match opening {
        Ok(Some(Ok(Message::Text(text)))) => text,
        // Sitting on a socket without a hello costs the address a failed hello, like a bad ticket.
        Err(_) => {
            state.limiter.check(Class::HelloFailure, address);
            return reject(sink, "expected a hello frame").await;
        }
        _ => return reject(sink, "expected a hello frame").await,
    };

    if is_from_door
        && let Ok(DoorFrame::Resume {
            state: sealed,
            last_ping,
        }) = serde_json::from_str(text.as_str())
    {
        let silent_ms = last_ping.map_or(0, |at| crate::store::now_ms() - at);
        let silent_for = Duration::from_millis(u64::try_from(silent_ms).unwrap_or(0));
        return take_up(sink, state, &sealed, silent_for).await;
    }
    let (ticket, protocol, greeting) = match serde_json::from_str::<ClientFrame>(text.as_str()) {
        Ok(ClientFrame::Hello {
            ticket,
            protocol,
            active,
            elsewhere,
        }) => (ticket, protocol, Greeting { active, elsewhere }),
        _ => return reject(sink, "expected a hello frame").await,
    };
    if protocol != PROTOCOL_VERSION {
        return reject(sink, "unsupported protocol version").await;
    }

    match state.store.redeem_ws_ticket(&ticket).await {
        Ok(Some(ctx)) => {
            let now = crate::store::now_ms();
            if let Err(err) = state.store.touch_trial_account(ctx.user_id, now).await {
                tracing::warn!(error = %err, "could not record a trial account visit");
            }
            admit_account(sink, state, ctx, How::Hello(greeting)).await
        }
        Ok(None) => {
            state.limiter.check(Class::HelloFailure, address);
            reject(sink, "invalid ticket").await
        }
        Err(_) => reject(sink, "invalid ticket").await,
    }
}

/// Goes on with a parked socket if its session still stands. Writes nothing.
async fn take_up(
    sink: &mut Sink,
    state: &AppState,
    sealed: &str,
    silent_for: Duration,
) -> Option<Opened> {
    let Some(parked) = Parked::open(&state.store, sealed) else {
        return reject(sink, "resync").await;
    };
    match state.store.live_session(parked.session_id()).await {
        Ok(Some(ctx)) if parked.is_of(&ctx) => {
            let parked = Box::new(parked);
            let how = How::TakenUp { parked, silent_for };
            admit_account(sink, state, ctx, how).await
        }
        _ => reject(sink, "resync").await,
    }
}

/// Refuses a turned-off connector and an account already holding its share of sockets.
async fn admit_account(
    sink: &mut Sink,
    state: &AppState,
    ctx: SessionContext,
    how: How,
) -> Option<Opened> {
    if ctx.connector.is_some_and(|grant| !grant.enabled) {
        return reject(sink, "an admin has turned this connector off").await;
    }
    let bot = ctx.connector.is_some() || state.store.is_bot(ctx.user_id).await.unwrap_or(false);
    match state.hub.try_hold_user_socket(ctx.user_id, bot) {
        Some(place) => Some(Opened {
            ctx,
            how,
            _place: place,
        }),
        None => reject(sink, "too many open connections for this account").await,
    }
}

/// Sends a final error frame and resolves to `None`.
async fn reject<T>(sink: &mut Sink, message: &str) -> Option<T> {
    let _ = send_frame(
        sink,
        &ServerFrame::Error {
            message: message.to_owned(),
        },
    )
    .await;
    None
}
