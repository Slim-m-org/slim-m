// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A canvas cursor held over HTTP, for a client with no socket: `PUT` and `DELETE /channels/{id}/canvas/cursor`.
//!
//! The server fans a held cursor out as the cursor events a socket relays, so every client draws it unchanged,
//! and counts the holder as viewing the board while it lives.

use std::time::{Duration, Instant};

use axum::extract::{Path, State};
use axum::http::StatusCode;
use serde::{Deserialize, Serialize};
use tokio::sync::broadcast::error::RecvError;

use super::canvas_write::canvas_access;
use crate::http::AppState;
use crate::http::error::ApiError;
use crate::http::extract::{AuthedLimited, CANVAS, Json};
use crate::http::messages::parse_uuid;
use crate::http::presence::heartbeat::ends_beat;
use crate::hub::{CanvasEvent, Event};
use crate::ids::{ChannelId, SessionId, UserId};
use crate::permissions::Permissions;
use crate::presence::held_cursors::{CursorDue, DEFAULT_TTL, HoldRefused, MAX_TTL};
use crate::store::{BOARD_MAX_X, BOARD_MAX_Y, BOARD_MIN_X, BOARD_MIN_Y};

#[derive(Deserialize)]
pub(super) struct CursorRequest {
    x: f64,
    y: f64,
    ttl_seconds: Option<u64>,
}

#[derive(Serialize)]
pub(super) struct CursorDto {
    ttl_seconds: u64,
    expires_at: i64,
}

fn inside_board(x: f64, y: f64) -> bool {
    (BOARD_MIN_X..=BOARD_MAX_X).contains(&x) && (BOARD_MIN_Y..=BOARD_MAX_Y).contains(&y)
}

fn publish_cursor(state: &AppState, key: (UserId, ChannelId), at: Option<(f64, f64)>) {
    let (user_id, channel_id) = key;
    let (x, y) = at.unwrap_or_default();
    state.hub.publish(Event::Canvas(CanvasEvent::CursorMoved {
        channel_id,
        user_id,
        x,
        y,
        left: at.is_none(),
    }));
}

/// `PUT /channels/{channel_id}/canvas/cursor`.
pub(super) async fn put_cursor(
    AuthedLimited(ctx): AuthedLimited<CANVAS>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
    Json(req): Json<CursorRequest>,
) -> Result<Json<CursorDto>, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let ttl_seconds = req.ttl_seconds.unwrap_or(DEFAULT_TTL.as_secs());
    if ttl_seconds == 0 || ttl_seconds > MAX_TTL.as_secs() {
        return Err(ApiError::BadRequest("ttl_seconds must be between 1 and 60"));
    }
    if !req.x.is_finite() || !req.y.is_finite() || !inside_board(req.x, req.y) {
        return Err(ApiError::BadRequest("the cursor must be inside the board"));
    }
    canvas_access(&state, ctx.user_id, channel_id).await?;

    // Subscribed before the cursor exists, so a revocation racing it cannot be missed.
    let events = state.hub.subscribe();
    let key = (ctx.user_id, channel_id);
    let held = state
        .hub
        .held_cursors()
        .hold(
            key,
            ctx.session_id,
            (req.x, req.y),
            Duration::from_secs(ttl_seconds),
            Instant::now(),
        )
        .map_err(|full| match full {
            HoldRefused::UserFull => ApiError::Conflict("too many boards hold your cursor"),
            HoldRefused::ChannelFull => ApiError::Conflict("too many cursors on this board"),
        })?;
    if let Some((generation, connection, first)) = held.timer {
        let viewers = state.hub.canvas_viewers();
        viewers.replace(
            ctx.user_id,
            connection,
            std::iter::once(channel_id).collect(),
            crate::store::now_ms(),
        );
        spawn_hold(state.clone(), events, (key, generation), first);
    }
    publish_cursor(&state, key, Some((req.x, req.y)));
    Ok(Json(CursorDto {
        ttl_seconds,
        expires_at: crate::store::now_ms() + i64::try_from(ttl_seconds * 1000).unwrap_or(0),
    }))
}

/// `DELETE /channels/{channel_id}/canvas/cursor`; idempotent.
pub(super) async fn delete_cursor(
    AuthedLimited(ctx): AuthedLimited<CANVAS>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let key = (ctx.user_id, channel_id);
    if let Some(connection) = state.hub.held_cursors().release(key) {
        state.hub.canvas_viewers().remove_connection(connection);
        publish_cursor(&state, key, None);
    }
    Ok(StatusCode::NO_CONTENT)
}

/// Ends the cursor, if this generation still holds it, and tells everyone it left.
fn end(state: &AppState, key: (UserId, ChannelId), generation: u64) {
    if let Some(connection) = state.hub.held_cursors().release_generation(key, generation) {
        state.hub.canvas_viewers().remove_connection(connection);
        publish_cursor(state, key, None);
    }
}

/// Whether the holder can still see the channel and draw on its open board.
async fn may_still_hold(state: &AppState, user_id: UserId, channel_id: ChannelId) -> bool {
    let needed = Permissions::VIEW_CHANNEL.union(Permissions::USE_CANVAS);
    let Ok(granted) = state
        .store
        .permissions_in_channel(user_id, channel_id)
        .await
    else {
        return false;
    };
    granted.contains(needed)
        && state
            .store
            .channel_canvas_open(channel_id)
            .await
            .is_ok_and(|open| open)
}

/// One task per held cursor: repeats the position, expires it, and ends it early when its session,
/// member or channel access goes away. A subscriber that lagged ends it too; the client puts again.
fn spawn_hold(
    state: AppState,
    mut events: tokio::sync::broadcast::Receiver<Event>,
    (key, generation): ((UserId, ChannelId), u64),
    first: Instant,
) {
    crate::sleep::work::spawn("canvas", async move {
        let mut wake = first;
        let mut epoch = state.hub.permissions_epoch();
        loop {
            let ended_early = tokio::select! {
                () = tokio::time::sleep_until(tokio::time::Instant::from_std(wake)) => false,
                event = events.recv() => match event {
                    Ok(event) => {
                        let Some(session) = held_session(&state, key, generation) else {
                            return;
                        };
                        ends_beat(&event, key.0, session)
                            || permissions_moved(&state, key, &mut epoch).await
                    }
                    Err(RecvError::Lagged(_)) => true,
                    Err(RecvError::Closed) => return,
                },
            };
            if ended_early {
                end(&state, key, generation);
                return;
            }
            if !run_due(&state, key, generation, &mut wake) {
                return;
            }
        }
    });
}

fn held_session(state: &AppState, key: (UserId, ChannelId), generation: u64) -> Option<SessionId> {
    state.hub.held_cursors().session_of(key, generation)
}

/// Whether the permissions epoch moved since last looked at, and the holder lost the board with it.
async fn permissions_moved(state: &AppState, key: (UserId, ChannelId), seen: &mut u64) -> bool {
    let now = state.hub.permissions_epoch();
    if now == *seen {
        return false;
    }
    *seen = now;
    !may_still_hold(state, key.0, key.1).await
}

/// Runs a due timer: repeats the position or ends the cursor. False when the task is done.
fn run_due(
    state: &AppState,
    key: (UserId, ChannelId),
    generation: u64,
    wake: &mut Instant,
) -> bool {
    match state
        .hub
        .held_cursors()
        .due(key, generation, Instant::now())
    {
        CursorDue::Wait { resend, next } => {
            if resend.is_some() {
                publish_cursor(state, key, resend);
            }
            *wake = next;
            true
        }
        CursorDue::Ended(connection) => {
            state.hub.canvas_viewers().remove_connection(connection);
            publish_cursor(state, key, None);
            false
        }
        CursorDue::Gone => false,
    }
}
