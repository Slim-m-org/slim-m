// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Ringing the other side of a DM call, and declining an incoming one.
//!
//! Split out of `voice.rs` to keep that file under the line budget, but
//! still the same check-in-front shape every route there already uses: the
//! ordinary DM permission check (`store/dms.rs::dm_permissions`, reached
//! through [`crate::store::Store::permissions_in_channel`]) is what refuses
//! a blocked party here exactly as it already refuses one a token or a
//! heartbeat - `CONNECT` is one of the bits a block removes, and starting a
//! ring is gated on it the same way minting a token already is.
//!
//! Answering has no route of its own: a callee's first heartbeat for this
//! channel already reaching `heartbeat` in `voice.rs` is what counts as
//! answering, so there is nothing more for this file to do about it. This
//! file only owns the two routes an ordinary join cannot express - starting
//! a ring, and refusing one without joining anything.
//!
//! Tearing down an unanswered ring's own caller lives in `lib.rs`, next to
//! `sweep_stale_voice_calls`, on the same short-interval sweep shape.

use axum::extract::DefaultBodyLimit;
use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::routing::{get, post};
use axum::{Json, Router};
use serde::Serialize;

use super::super::AppState;
use super::super::error::ApiError;
use super::super::extract::{Authed, enforce};
use super::super::messages::parse_uuid;
use super::super::write_refusal;
use super::voice_take_out::take_out;
use crate::hub::{Event, RingDecline};
use crate::ids::{CallRingId, ChannelId, UserId};
use crate::permissions::Permissions;
use crate::presence::Visibility;
use crate::ratelimit::Class;
use crate::voice::CallRingOutcome;

/// Every body here is a small JSON document; refused well before axum's 2 MB default.
const BODY_LIMIT: usize = 64 * 1024;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/channels/{channel_id}/voice/ring", post(ring))
        .route("/channels/{channel_id}/voice/ring/decline", post(decline))
        .route("/voice/rings/incoming", get(incoming))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Serialize)]
struct RingResponse {
    ring_id: String,
    timeout_ms: i64,
    /// Callees left unrung because they are on Do not disturb.
    do_not_disturb: Vec<String>,
}

#[derive(Serialize)]
struct IncomingRing {
    channel_id: String,
    ring_id: String,
    caller_id: String,
    remaining_ms: i64,
    /// Whether the call is end-to-end encrypted; absent where the server has none that are.
    #[serde(skip_serializing_if = "Option::is_none")]
    encrypted: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    normal_because: Option<&'static str>,
}

#[derive(Serialize)]
struct IncomingRings {
    rings: Vec<IncomingRing>,
}

/// The caller's own outstanding rings, for a client that connected after the
/// `call.ringing` frame was broadcast (a cold launch from a VoIP push).
///
/// Keyed on the authenticated account as the callee, so a ring is never
/// visible to anyone but its recipient. Nothing is claimed or consumed.
async fn incoming(
    Authed(ctx): Authed,
    parts: Parts,
    State(state): State<AppState>,
) -> Result<Json<IncomingRings>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::AuthedRead)?;
    let rings = state
        .voice
        .rings()
        .outstanding_for_at(ctx.user_id, std::time::Instant::now())
        .into_iter()
        .map(|(channel_id, ring_id, caller_id, left)| {
            let mode = state.voice.running_call(channel_id).map(|call| call.mode);
            IncomingRing {
                channel_id: channel_id.to_string(),
                ring_id: ring_id.to_string(),
                caller_id: caller_id.to_string(),
                remaining_ms: left.as_millis() as i64,
                encrypted: mode.map(|mode| mode.is_none()),
                normal_because: mode.flatten().map(crate::voice::NormalBecause::as_str),
            }
        })
        .collect();
    Ok(Json(IncomingRings { rings }))
}

/// Starts ringing every other participant of a DM call.
///
/// `VIEW_CHANNEL` and `CONNECT` are the gate, the same pair minting a token
/// already requires: a ring for a room the caller could not join tells the
/// other side nothing real, and a blocked party never reaches this far.
///
/// Refuses anything that is not a DM the caller is in (`NotFound`): ringing
/// is meaningless for a channel with any other shape, and a caller's own
/// personal space (a DM with themself) has nobody on the other end to ring.
/// A group rings everyone else on its roster; the first to join answers for all.
/// With anyone already in the call the ring ends at once as answered and nobody
/// is rung: the caller is joining a live call. Nobody who blocked the caller, or whom
/// the caller blocked, is rung or told, and the caller sees nothing of why. Nobody on Do not disturb is told;
/// with only connected ones left it ends at once as a missed call. One offline on
/// Do not disturb rings silently until the timeout, as anyone offline would.
///
/// A second ring for the same channel replaces whatever was already
/// outstanding - see [`crate::voice::CallRings`] - since a caller trying
/// again is the same call, not a second one stacked on top of the first.
///
/// Nobody is rung until the caller is in the call: a caller still connecting
/// is announced by its first heartbeat instead.
async fn ring(
    Authed(ctx): Authed,
    parts: Parts,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
) -> Result<Json<RingResponse>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Ring)?;
    let channel_id = ChannelId(parse_uuid(&channel_id)?);

    if !state.voice.is_enabled() {
        return Err(ApiError::NotConfigured(
            "this server has no voice configured",
        ));
    }

    let Some(participants) = state.store.dm_participants(channel_id).await? else {
        return Err(ApiError::NotFound("no such DM channel"));
    };
    if !participants.contains(&ctx.user_id) {
        return Err(ApiError::Forbidden);
    }
    let callees: Vec<UserId> = participants
        .into_iter()
        .filter(|participant| *participant != ctx.user_id)
        .collect();
    if callees.is_empty() {
        return Err(ApiError::NotFound("nobody else is here to ring"));
    }

    let needed = Permissions::VIEW_CHANNEL.union(Permissions::CONNECT);
    write_refusal::require(&state, ctx.user_id, channel_id, needed).await?;

    let in_call = state
        .voice
        .in_call_at(channel_id, std::time::Instant::now());
    if callees.iter().any(|callee| in_call.contains(callee)) {
        // Pressing Call on a live call joins it: nobody else is rung and nothing is missed.
        if let Some(own) = state.voice.rings().cancel(channel_id, ctx.user_id) {
            announce_replaced(&state, channel_id, ctx.user_id, (own.ring_id, ctx.user_id));
        }
        let ring_id = ended_at_once(&state, channel_id, CallRingOutcome::Answered);
        return Ok(Json(RingResponse::ended(ring_id, Vec::new())));
    }
    let (callees, blockers) = without_blocked_pairs(&state, ctx.user_id, callees).await?;
    let DoNotDisturb {
        mut rung,
        mut quiet,
        shown: do_not_disturb,
    } = split_off_do_not_disturb(&state, callees).await?;
    // A blocker is rung silently, so the caller cannot tell a block from a quiet callee.
    rung.extend(&blockers);
    quiet.extend(&blockers);
    let callees = rung;
    if callees.is_empty() {
        // Another participant's own pending ring is theirs to end.
        if let Some(own) = state.voice.rings().cancel(channel_id, ctx.user_id) {
            announce_replaced(&state, channel_id, ctx.user_id, (own.ring_id, ctx.user_id));
        }
        crate::voice::note_call_ended(&state.store, channel_id, ctx.user_id).await;
        let ring_id = ended_at_once(&state, channel_id, CallRingOutcome::TimedOut);
        // Nothing rang, and a missed-call push would disturb them all the same.
        crate::voice::record_finished_call(
            &state.store,
            &state.hub,
            &crate::push::PushSender::disabled(),
            channel_id,
            ring_id,
            ctx.user_id,
            CallRingOutcome::TimedOut,
        )
        .await;
        return Ok(Json(RingResponse::ended(ring_id, do_not_disturb)));
    }

    let (ring_id, replaced) =
        state
            .voice
            .rings()
            .start_with_quiet(channel_id, ctx.user_id, &callees, &quiet);
    if let Some(replaced) = replaced {
        announce_replaced(&state, channel_id, ctx.user_id, replaced);
    }
    // Checked after starting, so a first heartbeat landing in between still announces it.
    if state.voice.has_heartbeat(ctx.user_id, channel_id) {
        announce_if_pending(&state, channel_id, ctx.user_id);
    }

    Ok(Json(RingResponse {
        ring_id: ring_id.to_string(),
        timeout_ms: crate::voice::RING_TIMEOUT.as_millis() as i64,
        do_not_disturb,
    }))
}

impl RingResponse {
    fn ended(ring_id: CallRingId, do_not_disturb: Vec<String>) -> Self {
        Self {
            ring_id: ring_id.to_string(),
            timeout_ms: 0,
            do_not_disturb,
        }
    }
}

/// Splits off callees on either side of a block with the caller: those the caller blocked are dropped, and those who blocked the caller come back apart; a group keeps everyone's permissions after a block.
async fn without_blocked_pairs(
    state: &AppState,
    caller: UserId,
    callees: Vec<UserId>,
) -> Result<(Vec<UserId>, Vec<UserId>), ApiError> {
    let blockers = state.store.blockers_of(caller).await?;
    let blocked = state.store.blocked_ids(caller).await?;
    let (blocking, rest): (Vec<_>, Vec<_>) = callees
        .into_iter()
        .filter(|callee| !blocked.contains(callee))
        .partition(|callee| blockers.contains(callee));
    Ok((rest, blocking))
}

/// The callees split by Do not disturb, which blocks a ring on every device.
struct DoNotDisturb {
    /// Everyone the ring counts as ringing, `quiet` included.
    rung: Vec<UserId>,
    /// Offline on Do not disturb: rung but never told, since presence shows them offline whatever they chose.
    quiet: Vec<UserId>,
    /// Connected on Do not disturb: not rung, and reported to the caller.
    shown: Vec<String>,
}

async fn split_off_do_not_disturb(
    state: &AppState,
    callees: Vec<UserId>,
) -> Result<DoNotDisturb, ApiError> {
    let visibility = state.store.presence_visibility_many(&callees).await?;
    let presence = state.hub.presence();
    let mut split = DoNotDisturb {
        rung: Vec::new(),
        quiet: Vec::new(),
        shown: Vec::new(),
    };
    for callee in callees {
        if visibility.get(&callee) != Some(&Visibility::Dnd) {
            split.rung.push(callee);
        } else if presence.is_connected(callee) {
            split.shown.push(callee.to_string());
        } else {
            split.quiet.push(callee);
            split.rung.push(callee);
        }
    }
    Ok(split)
}

/// Ends a ring a newer attempt took over. Announced so its caller stops ringing
/// out, but not recorded: the newer attempt gets the one record.
fn announce_replaced(
    state: &AppState,
    channel_id: ChannelId,
    caller_id: UserId,
    (replaced_id, replaced_caller): (CallRingId, UserId),
) {
    let outcome = if replaced_caller == caller_id {
        CallRingOutcome::Canceled
    } else {
        CallRingOutcome::Answered
    };
    state.hub.publish(Event::CallRingEnded {
        channel_id,
        ring_id: replaced_id,
        outcome,
    });
}

/// A ring with nobody left to ring ends as `outcome` before anyone hears it.
fn ended_at_once(state: &AppState, channel_id: ChannelId, outcome: CallRingOutcome) -> CallRingId {
    let ring_id = CallRingId::generate();
    state.hub.publish(Event::CallRingEnded {
        channel_id,
        ring_id,
        outcome,
    });
    ring_id
}

/// Rings the callees of `caller_id`'s pending ring in `channel_id`, once the
/// caller is in the call; a no-op for a ring already announced or not theirs.
pub(crate) fn announce_if_pending(state: &AppState, channel_id: ChannelId, caller_id: UserId) {
    let Some((ring_id, callees)) = state.voice.rings().announce(channel_id, caller_id) else {
        return;
    };
    // A ring whose only callees are offline on Do not disturb tells nobody, not even an empty frame.
    if callees.is_empty() {
        return;
    }
    state.hub.publish(Event::CallRinging {
        channel_id,
        ring_id,
        caller_id,
        callees: callees.iter().copied().collect(),
        mode: state.voice.running_call(channel_id).map(|call| call.mode),
    });
    for callee in callees {
        state
            .push
            .notify_call_ring(state.store.clone(), channel_id, ring_id, caller_id, callee);
    }
}

/// Declines an incoming DM call ring.
///
/// No `CONNECT` check, unlike every other voice route but `forget_heartbeat`:
/// refusing a call reveals and grants nothing about the room itself, only
/// that this caller chose not to join it, so a permission revoked mid-ring
/// must not be what blocks declining it.
///
/// Idempotent: declining a ring that already ended some other way (answered,
/// canceled, timed out) finds nothing outstanding and simply succeeds.
///
/// Evicts the caller from the SFU room on a real decline, best-effort: they
/// may already have joined while the ring was outstanding, and a decline
/// must free the room now rather than waiting on the ring's own timeout.
async fn decline(
    Authed(ctx): Authed,
    parts: Parts,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    let channel_id = ChannelId(parse_uuid(&channel_id)?);

    let declined = state.voice.rings().decline(channel_id, ctx.user_id);
    // Only the last callee declining ends the ring; until then it rings on for the others.
    if let Some(declined) = declined.as_ref().filter(|declined| !declined.ended) {
        stop_own_devices(&state, channel_id, declined.ring_id, ctx.user_id);
    }
    if let Some(declined) = declined.filter(|declined| declined.ended) {
        let (ring_id, caller_id) = (declined.ring_id, declined.caller_id);
        // Somebody who joined without being rung keeps the call going for the caller.
        let live = state
            .voice
            .in_call_at(channel_id, std::time::Instant::now())
            .iter()
            .any(|user| *user != caller_id && *user != ctx.user_id);
        if !live {
            crate::voice::note_call_ended(&state.store, channel_id, caller_id).await;
        }
        state.hub.publish(Event::CallRingEnded {
            channel_id,
            ring_id,
            outcome: CallRingOutcome::Declined,
        });
        record_call(
            &state,
            channel_id,
            ring_id,
            caller_id,
            CallRingOutcome::Declined,
        )
        .await;
        // They may have still been on an earlier answered call, which their own hangup can no longer end.
        if !live {
            take_out(&state, channel_id, caller_id, "their ring was declined").await;
        }
    }
    Ok(StatusCode::NO_CONTENT)
}

/// The ring is over for one callee: their other devices, phones included, stop ringing.
fn stop_own_devices(state: &AppState, channel_id: ChannelId, ring_id: CallRingId, user_id: UserId) {
    state.hub.publish(Event::CallRingDeclined(RingDecline {
        user_id,
        channel_id,
        ring_id,
    }));
    state
        .push
        .notify_ring_declined(state.store.clone(), channel_id, ring_id, user_id);
}

/// [`crate::voice::record_finished_call`] for a handler holding the whole `AppState`, which also
/// remembers an answered call so [`finish_call`] can give its record a length.
pub(crate) async fn record_call(
    state: &AppState,
    channel_id: ChannelId,
    ring_id: CallRingId,
    caller_id: crate::ids::UserId,
    outcome: CallRingOutcome,
) {
    let open = crate::voice::record_finished_call(
        &state.store,
        &state.hub,
        &state.push,
        channel_id,
        ring_id,
        caller_id,
        outcome,
    )
    .await;
    if let Some(open) = open {
        crate::voice::begin_answered_call(&state.store, &state.hub, &state.voice, channel_id, open)
            .await;
    }
}

/// [`crate::voice::finish_answered_call`] for a handler holding the whole `AppState`.
pub(crate) async fn finish_call(state: &AppState, channel_id: ChannelId) {
    crate::voice::finish_answered_call(&state.store, &state.hub, &state.voice, channel_id).await;
}
