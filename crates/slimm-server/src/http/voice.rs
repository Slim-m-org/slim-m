// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Joining a channel's voice room, and seeing who else already has. A minted
//! token is a credential the SFU trusts, so what a caller may do in a room is
//! decided here once; eviction makes a kick take effect before the token
//! lapses. See docs/internals.md for the heartbeat and roster reasoning.

use axum::extract::DefaultBodyLimit;
use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::middleware::from_fn;
use axum::routing::{get, post, put};
use axum::{Json, Router};
use serde::{Deserialize, Serialize};

use super::AppState;
use super::error::ApiError;
use super::escalation::escalation_guard;
use super::extract::{Authed, Query, enforce};
use super::messages::parse_uuid;
use super::post_commit::run_to_completion;
use super::role_ladder::Ladder;
use crate::hub::Event;
use crate::ids::{ChannelId, DeviceId, UserId};
use crate::permissions::Permissions;
use crate::presence::Visibility;
use crate::ratelimit::Class;
use crate::store::{Channel, DM_CHANNEL_KIND};
use crate::voice::{CallRingOutcome, RoomToken, VoiceDevice, VoiceError};

pub(super) mod voice_access;
pub(super) mod voice_afk;
pub(super) mod voice_call_audio;
pub(super) mod voice_calls;
pub(super) mod voice_grants;
mod voice_held;
pub(super) mod voice_join_gates;
pub(super) mod voice_move;
pub(super) mod voice_notice;
pub(super) mod voice_notify_prefs;
pub(super) mod voice_one_call;
pub(super) mod voice_ring;
pub(super) mod voice_rooms;
pub(super) mod voice_self_state;
pub(super) mod voice_transcript_marks;
pub(super) mod voice_transcription;
pub(super) mod voice_transcripts;
pub(super) mod voice_tts;
pub(super) mod voice_webhook;

/// Every body here is a small JSON document; refused well before axum's 2 MB default.
const BODY_LIMIT: usize = 64 * 1024;

/// The longest tab id taken; the web client makes its own as 32 lowercase hex characters.
const MAX_TAB_LEN: usize = 64;

/// The tab a browser keeps for itself, since every tab of one profile shares one session.
#[derive(Deserialize)]
struct TabParams {
    tab: Option<String>,
}

#[derive(Deserialize)]
struct TokenParams {
    tab: Option<String>,
    /// Set by a client rejoining by itself after a drop, which gives way to a call made since.
    #[serde(default)]
    automatic: bool,
}

impl TabParams {
    fn device(self, device_id: DeviceId) -> Result<VoiceDevice, ApiError> {
        let tab = self.tab.filter(|tab| !tab.is_empty());
        if tab.as_ref().is_some_and(|tab| !is_tab_id(tab)) {
            return Err(ApiError::BadRequest(
                "tab must be up to 64 lowercase hex characters",
            ));
        }
        Ok(VoiceDevice { device_id, tab })
    }
}

fn is_tab_id(tab: &str) -> bool {
    tab.len() <= MAX_TAB_LEN && tab.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/channels/{channel_id}/voice/token", post(token))
        .route("/channels/{channel_id}/voice/roster", get(roster))
        .route(
            "/channels/{channel_id}/voice/heartbeat",
            post(heartbeat)
                .delete(forget_heartbeat)
                .layer(from_fn(run_to_completion)),
        )
        .route(
            "/channels/{channel_id}/voice/deafened",
            put(voice_self_state::set_deafened),
        )
        .route(
            "/channels/{channel_id}/voice/speaking",
            post(voice_afk::report_speaking),
        )
        .route(
            "/channels/{channel_id}/voice/muted",
            put(voice_self_state::set_muted),
        )
        .route(
            "/channels/{channel_id}/voice/participants/{user_id}/kick",
            post(kick).layer(from_fn(run_to_completion)),
        )
        .route(
            "/channels/{channel_id}/voice/participants/{user_id}/move",
            post(voice_move::move_participant).layer(from_fn(run_to_completion)),
        )
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Serialize)]
struct TokenResponse {
    url: String,
    room: String,
    token: String,
    expires_at: i64,
    can_publish: bool,
}

impl From<RoomToken> for TokenResponse {
    fn from(t: RoomToken) -> Self {
        Self {
            url: t.url,
            room: t.room,
            token: t.token,
            expires_at: t.expires_at,
            can_publish: t.can_publish,
        }
    }
}

/// The channel itself, refused unless it can host a call: a voice channel, a canvas channel with its call on, or a direct message
/// (whose permissions already limit it to its parties). A text channel or thread has no room.
async fn callable_channel(state: &AppState, channel_id: ChannelId) -> Result<Channel, ApiError> {
    state
        .store
        .channel(channel_id)
        .await?
        .filter(|c| c.hosts_call() || c.parent_message_id.is_none() && c.kind == DM_CHANNEL_KIND)
        .ok_or(ApiError::BadRequest("that channel has no voice room"))
}

/// What a token for this room may carry, refused unless the caller may join it.
async fn join_rights(
    state: &AppState,
    user_id: UserId,
    channel_id: ChannelId,
) -> Result<(Permissions, Channel), ApiError> {
    let permissions = voice_held::to_enter(state, user_id, channel_id).await?;
    let needed = Permissions::VIEW_CHANNEL.union(Permissions::CONNECT);
    if !permissions.contains(needed) {
        return Err(ApiError::Forbidden);
    }
    let channel = callable_channel(state, channel_id).await?;
    // The draw grant follows the board, so a closed one hands out no data channel.
    let permissions = match channel.canvas_open() {
        true => permissions,
        false => permissions.remove(Permissions::USE_CANVAS),
    };
    Ok((permissions, channel))
}

/// Mints a short-lived join token for this channel's voice room.
///
/// `CONNECT` is the gate. `SPEAK` and `USE_CANVAS` are not checked here as
/// pass or fail: they are carried into the token as grants, so somebody with
/// listen-only rights gets in with a token that cannot publish, and the SFU
/// enforces that rather than the client being trusted to hide a button.
///
/// A nonexistent channel grants no permissions, so it refuses identically to a
/// channel the caller may not join, revealing neither.
///
/// Deliberately does not publish [`Event::VoiceActivityChanged`]: minting a
/// token is not joining, only being handed the credential to try. The first
/// heartbeat, sent once the client has actually connected to the SFU, is the
/// real signal; publishing here as well would notify for a token that is
/// never redeemed.
async fn token(
    Authed(ctx): Authed,
    parts: Parts,
    Path(channel_id): Path<String>,
    Query(params): Query<TokenParams>,
    State(state): State<AppState>,
) -> Result<Json<TokenResponse>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let device = TabParams { tab: params.tab }.device(ctx.device_id)?;

    let (permissions, channel) = join_rights(&state, ctx.user_id, channel_id).await?;
    self::voice_rooms::check_join(&state, &channel, ctx.user_id).await?;
    let now = super::module_hooks::check_permission(
        &state,
        ctx.user_id,
        (super::module_hooks::Action::VoiceJoin, Some(channel_id)),
        join_rights(&state, ctx.user_id, channel_id),
    )
    .await?;
    // The token carries what the caller holds now, not what they held before the hook.
    let permissions = match now {
        Some((held, channel)) => {
            self::voice_rooms::check_join(&state, &channel, ctx.user_id).await?;
            held
        }
        None => permissions,
    };
    let grants = voice_grants::allowed(&state, ctx.user_id, channel_id, permissions).await;

    if params.automatic {
        voice_one_call::check_comeback(&state, ctx.user_id, channel_id, &device).await?;
    }

    // The token's name comes from the account, never from what the caller sends.
    let profile = state.store.user_profile(ctx.user_id).await?;
    let display_name = profile
        .as_ref()
        .map(|u| u.display_name.as_str())
        .unwrap_or("unknown");

    match state
        .voice
        .mint_with(channel_id, ctx.user_id, grants, display_name, device)
    {
        Ok(token) => {
            tracing::debug!(%channel_id, user_id = %ctx.user_id, automatic = params.automatic, "voice: join token issued");
            state
                .voice
                .asked_calls()
                .note(ctx.user_id, channel_id, grants);
            Ok(Json(token.into()))
        }
        // No SFU is a supported configuration, not a fault; say so plainly.
        Err(VoiceError::Unavailable) => Err(ApiError::NotConfigured(
            "this server has no voice configured",
        )),
        Err(VoiceError::Internal(err)) => Err(err.into()),
    }
}

/// Refreshes proof that the caller is still on this channel's call, gated on
/// `CONNECT`. A first heartbeat is a join: it publishes the activity change
/// and answers a ring naming the caller, claiming the ring before recording
/// the heartbeat so the timeout sweep cannot also take it.
async fn heartbeat(
    Authed(ctx): Authed,
    parts: Parts,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    let channel_id = ChannelId(parse_uuid(&channel_id)?);

    if !state.voice.is_enabled() {
        return Err(ApiError::NotConfigured(
            "this server has no voice configured",
        ));
    }

    let permissions = voice_held::to_stay(&state, ctx.user_id, channel_id).await?;
    let needed = Permissions::VIEW_CHANNEL.union(Permissions::CONNECT);
    if !permissions.contains(needed) {
        // Still beating means still in the room, whatever change took the access away.
        voice_access::evict_refused_heartbeat(&state, ctx.user_id, channel_id).await;
        return Err(ApiError::Forbidden);
    }
    let channel = callable_channel(&state, channel_id).await?;

    // Only a first join answers; see this function's own doc for both halves of why.
    let answered = if state.voice.has_heartbeat(ctx.user_id, channel_id) {
        None
    } else {
        voice_join_gates::check_first_heartbeat(&state, &channel, ctx.user_id).await?;
        state.voice.rings().answer(channel_id, ctx.user_id)
    };

    state.voice.move_permits().beat(ctx.user_id, channel_id);
    let is_a_real_join = state
        .voice
        .record_heartbeat_reporting_new(ctx.user_id, channel_id);
    if is_a_real_join {
        // A rejoin starts the silence clock over; the leave left the old one for the sweep to find.
        state
            .voice
            .afk()
            .touch_at(ctx.user_id, channel_id, std::time::Instant::now());
        // A report sent before this first beat could not nudge, so the cached read may predate it.
        state.voice.roster_cache().invalidate(channel_id);
        state
            .hub
            .publish(Event::VoiceActivityChanged { channel_id });
        let (store, voice) = (state.store.clone(), state.voice.clone());
        tokio::spawn(async move {
            crate::reopen_deferred(&store, &voice, channel_id).await;
        });
    }
    self::voice_ring::announce_if_pending(&state, channel_id, ctx.user_id);
    if let Some((ring_id, caller_id)) = answered {
        state.hub.publish(Event::CallRingEnded {
            channel_id,
            ring_id,
            outcome: CallRingOutcome::Answered,
        });
        self::voice_ring::record_call(
            &state,
            channel_id,
            ring_id,
            caller_id,
            CallRingOutcome::Answered,
        )
        .await;
    }
    Ok(StatusCode::NO_CONTENT)
}

/// Drops the caller's heartbeat after a clean leave, so the sweep never calls
/// the SFU about someone already gone. Authentication only: forgetting your
/// own liveness exposes nothing, and a revoked permission must not block
/// cleanup. Also cancels a ring the caller started.
async fn forget_heartbeat(
    Authed(ctx): Authed,
    parts: Parts,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let was_really_on_the_call = state
        .voice
        .forget_heartbeat_reporting_removed(ctx.user_id, channel_id);
    if was_really_on_the_call {
        state
            .hub
            .publish(Event::VoiceActivityChanged { channel_id });
        // A bot's watch session ends with its place on the call.
        super::watch_session::end_for_departed(&state, ctx.user_id, channel_id).await?;
        voice_ring::finish_call(&state, channel_id).await;
    }
    // See this function's own doc for why this runs regardless of the above.
    if let Some(canceled) = state.voice.rings().cancel(channel_id, ctx.user_id) {
        let ring_id = canceled.ring_id;
        state.hub.publish(Event::CallRingEnded {
            channel_id,
            ring_id,
            outcome: CallRingOutcome::Canceled,
        });
        // A ring that never went out is no missed call.
        if !canceled.announced {
            return Ok(StatusCode::NO_CONTENT);
        }
        let push = crate::voice::push_if_heard(&state.push, canceled.heard);
        crate::voice::record_finished_call(
            &state.store,
            &state.hub,
            &push,
            channel_id,
            ring_id,
            ctx.user_id,
            CallRingOutcome::Canceled,
        )
        .await;
    }
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Serialize)]
struct RosterParticipantDto {
    user_id: String,
    display_name: String,
    is_sharing_screen: bool,
    has_video: bool,
    is_muted: bool,
    is_deafened: bool,
    /// Whether this is the caller's own connection from the device asking, so a leftover of it never reads as another device.
    this_device: bool,
}

#[derive(Serialize)]
struct RosterResponse {
    participants: Vec<RosterParticipantDto>,
    call_age_ms: Option<i64>,
}

/// Who is in a channel's voice room, gated on `VIEW_CHANNEL` like reading its
/// messages. Hidden participants are left out for everyone but themselves,
/// and `call_age_ms` is computed over the shown list so it cannot betray
/// one. An unreachable SFU answers 503, since that is not an empty room.
async fn roster(
    Authed(ctx): Authed,
    parts: Parts,
    Path(channel_id): Path<String>,
    Query(tab): Query<TabParams>,
    State(state): State<AppState>,
) -> Result<Json<RosterResponse>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::AuthedRead)?;
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let device = tab.device(ctx.device_id)?;

    let permissions = state
        .store
        .permissions_in_channel(ctx.user_id, channel_id)
        .await?;
    if !permissions.contains(Permissions::VIEW_CHANNEL) {
        return Err(ApiError::Forbidden);
    }

    let connected = match state.voice.list_participants_shared(channel_id).await {
        Ok(list) => list,
        Err(VoiceError::Unavailable) => {
            return Err(ApiError::NotConfigured(
                "this server has no voice configured",
            ));
        }
        Err(VoiceError::Internal(err)) => {
            tracing::warn!(%err, "could not list a channel's voice participants");
            return Err(ApiError::Unavailable);
        }
    };

    // One batched lookup rather than one per participant; see `Store::presence_visibility_many`.
    let other_ids: Vec<UserId> = connected
        .iter()
        .map(|p| p.user_id)
        .filter(|&id| id != ctx.user_id)
        .collect();
    let visibilities = state.store.presence_visibility_many(&other_ids).await?;

    let mut earliest_join: Option<i64> = None;
    let mut participants = Vec::with_capacity(connected.len());
    let my_device = state.voice.device_tag(channel_id, device);
    for participant in connected {
        if participant.user_id != ctx.user_id
            && visibilities.get(&participant.user_id) == Some(&Visibility::Hidden)
        {
            continue;
        }
        earliest_join = earliest_join
            .into_iter()
            .chain(participant.joined_at_ms)
            .min();
        let this_device = participant.user_id == ctx.user_id
            && voice_one_call::is_device(&participant, my_device.as_deref(), ctx.device_id);
        participants.push(RosterParticipantDto {
            this_device,
            user_id: participant.user_id.to_string(),
            display_name: participant.display_name,
            is_sharing_screen: participant.is_sharing_screen,
            has_video: participant.has_video,
            is_muted: participant.is_muted,
            is_deafened: participant.is_deafened,
        });
    }

    // An age rather than a start time, so a client with a skewed clock still reads the same call length.
    let call_age_ms = match earliest_join {
        Some(joined) => {
            let began = voice_calls::call_start(&state, ctx.user_id, channel_id, joined).await?;
            Some((crate::store::now_ms() - began).max(0))
        }
        None => None,
    };
    Ok(Json(RosterResponse {
        participants,
        call_age_ms,
    }))
}

/// Evicts a participant from a channel's voice room, gated on `KICK_MEMBERS`
/// in that channel (so the escalation check compares channel-scoped grants)
/// and on outranking the target on the role ladder, unless the Space owner.
/// Idempotent, since the SFU is the authority on who is connected; taking
/// away `CONNECT` is what keeps them out afterwards.
async fn kick(
    Authed(ctx): Authed,
    parts: Parts,
    Path((channel_id, user_id)): Path<(String, String)>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let target = UserId(parse_uuid(&user_id)?);

    let permissions = state
        .store
        .permissions_in_channel(ctx.user_id, channel_id)
        .await?;
    if !permissions.contains(Permissions::VIEW_CHANNEL.union(Permissions::KICK_MEMBERS)) {
        return Err(ApiError::Forbidden);
    }

    let caller_granted = state
        .store
        .granted_permissions_in_channel(ctx.user_id, channel_id)
        .await?;
    let target_granted = state
        .store
        .granted_permissions_in_channel(target, channel_id)
        .await?;
    escalation_guard(caller_granted, target_granted)?;
    if ctx.user_id != target {
        Ladder::of(&state, ctx.user_id)
            .await?
            .reach_member(&state, target)
            .await?;
    }

    match state.voice.remove_participant(channel_id, target).await {
        Ok(()) => {
            if let Err(err) = voice_move::record_kick(&state, ctx.user_id, target, channel_id).await
            {
                tracing::warn!(
                    ?err,
                    "voice kick done, but its history entry was not written"
                );
            }
            Ok(StatusCode::NO_CONTENT)
        }
        Err(VoiceError::Unavailable) => Err(ApiError::NotConfigured(
            "this server has no voice configured",
        )),
        // Unreachable SFU is a 503, not a 500; see the note on this function.
        Err(VoiceError::Internal(err)) => {
            tracing::warn!(%err, "could not evict a voice participant");
            Err(ApiError::Unavailable)
        }
    }
}
