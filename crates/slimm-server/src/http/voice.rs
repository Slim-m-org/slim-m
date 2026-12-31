// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Joining a channel's voice room, and seeing who else already has. A minted
//! token is a credential the SFU trusts, so what a caller may do in a room is
//! decided here once; eviction makes a kick take effect before the token
//! lapses. See docs/internals.md for the heartbeat and roster reasoning.

use axum::extract::DefaultBodyLimit;
use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::routing::{delete, post, put};
use axum::{Json, Router};
use serde::{Deserialize, Serialize};

use super::AppState;
use super::error::ApiError;
use super::escalation::escalation_guard;
use super::extract::{Authed, Query, enforce};
use super::messages::parse_uuid;
use super::role_ladder::Ladder;
use super::write_refusal;
use crate::hub::Event;
use crate::ids::{ChannelId, DeviceId, UserId};
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::store::{Channel, DM_CHANNEL_KIND, now_ms};
use crate::voice::{
    CALL_CARD_VERSION, CallRingOutcome, RoomToken, RunningCall, VoiceDevice, VoiceError,
};

pub(super) mod voice_access;
pub(super) mod voice_afk;
pub(super) mod voice_call_audio;
pub(super) mod voice_calls;
pub(super) mod voice_encryption;
pub(super) mod voice_grants;
pub(super) mod voice_hands;
mod voice_heartbeat;
mod voice_held;
pub(super) mod voice_join_gates;
pub(super) mod voice_keys;
pub(super) mod voice_move;
pub(super) mod voice_notice;
pub(super) mod voice_notify_prefs;
pub(super) mod voice_one_call;
pub(super) mod voice_ring;
pub(super) mod voice_rooms;
pub(super) mod voice_rosters;
pub(super) mod voice_self_state;
pub(crate) mod voice_sent;
pub(super) mod voice_take_out;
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
    /// Set by a client following a move somebody made; only the device that holds the call may.
    #[serde(default)]
    moved: bool,
    /// How long ago the person pressed, for a join that waited for the server to come back.
    waited_ms: Option<u64>,
    /// The highest version of the call key formats the app can do; absent for one that has none.
    encryption: Option<u8>,
    /// Set once the caller agreed to a direct or group call that is not encrypted.
    #[serde(default)]
    not_encrypted: bool,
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
        .route(
            "/channels/{channel_id}/voice/heartbeat",
            post(voice_heartbeat::beat).delete(forget_heartbeat),
        )
        .route(
            "/channels/{channel_id}/voice/deafened",
            put(voice_self_state::set_deafened),
        )
        .route(
            "/channels/{channel_id}/voice/hand",
            put(voice_hands::set_own),
        )
        .route(
            "/channels/{channel_id}/voice/hands",
            delete(voice_hands::lower_all),
        )
        .route(
            "/channels/{channel_id}/voice/hands/{user_id}",
            delete(voice_hands::lower),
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
            post(kick),
        )
        .route(
            "/channels/{channel_id}/voice/participants/{user_id}/move",
            post(voice_move::move_participant),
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
    /// Set for the AFK channel, where nobody speaks or raises a hand.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    is_afk_channel: bool,
    /// Set on a rejoin asked with `automatic=true`, which this server refuses unless the call is
    /// still that device's. An app that must know this stays out when it is missing.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    comeback_checked: bool,
    /// What the call is; absent where encrypted calls are switched off.
    #[serde(skip_serializing_if = "Option::is_none")]
    call: Option<voice_encryption::CallModeDto>,
}

impl TokenResponse {
    fn new(t: RoomToken, call: Option<RunningCall>) -> Self {
        Self {
            url: t.url,
            room: t.room,
            token: t.token,
            expires_at: t.expires_at,
            can_publish: t.can_publish,
            is_afk_channel: false,
            comeback_checked: false,
            call: call.map(Into::into),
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
    is_comeback: bool,
) -> Result<(Permissions, Channel), ApiError> {
    let permissions = match is_comeback {
        true => voice_held::to_stay(state, user_id, channel_id).await?,
        false => voice_held::to_enter(state, user_id, channel_id).await?,
    };
    let needed = Permissions::VIEW_CHANNEL.union(Permissions::CONNECT);
    if !permissions.contains(needed) {
        let missing = needed.remove(permissions);
        return Err(write_refusal::refusal(state, user_id, channel_id, missing).await?);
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

    let rights = || join_rights(&state, ctx.user_id, channel_id, params.automatic);
    let (permissions, channel) = rights().await?;
    let is_still_on = params.automatic
        && voice_one_call::is_still_on(&state, ctx.user_id, channel_id, &device).await?;
    let now = if is_still_on {
        self::voice_rooms::check_rejoin(&state, &channel, ctx.user_id).await?;
        None
    } else {
        self::voice_rooms::check_join(&state, &channel, ctx.user_id).await?;
        super::module_hooks::check_permission(
            &state,
            ctx.user_id,
            (super::module_hooks::Action::VoiceJoin, Some(channel_id)),
            rights(),
        )
        .await?
    };
    // The token carries what the caller holds now, not what they held before the hook.
    let (permissions, channel) = match now {
        Some((held, channel)) => {
            self::voice_rooms::check_join(&state, &channel, ctx.user_id).await?;
            (held, channel)
        }
        None => (permissions, channel),
    };
    let grants = voice_grants::allowed(&state, ctx.user_id, channel_id, permissions).await;

    let comeback = voice_one_call::Comeback {
        automatic: params.automatic,
        moved: params.moved,
        waited_ms: params.waited_ms,
    };
    voice_one_call::check_comeback(&state, ctx.user_id, channel_id, &device, comeback).await?;

    let joining = voice_encryption::Joining {
        user_id: ctx.user_id,
        can_encrypt: params.encryption.is_some_and(|v| v >= CALL_CARD_VERSION),
        agrees_to_normal: params.not_encrypted,
    };
    // A server without voice begins no call, and says so below.
    let call = match state.voice.is_enabled() {
        true => voice_encryption::settle(&state, &channel, joining).await?,
        false => None,
    };

    // The token's name comes from the account, never from what the caller sends.
    let profile = state.store.user_profile(ctx.user_id).await?;
    let display_name = profile
        .as_ref()
        .map(|u| u.display_name.as_str())
        .unwrap_or("unknown");

    match state.voice.mint_with(
        channel_id,
        ctx.user_id,
        grants,
        display_name,
        device.clone(),
    ) {
        Ok(token) => {
            tracing::debug!(%channel_id, user_id = %ctx.user_id, automatic = params.automatic, "voice: join token issued");
            state
                .voice
                .asked_calls()
                .note(ctx.user_id, channel_id, grants, joining.can_encrypt);
            if comeback.is_a_press() && !state.store.is_bot(ctx.user_id).await? {
                voice_one_call::choose(&state, ctx.user_id, channel_id, &device).await?;
                state.voice.rings().answering(channel_id, ctx.user_id);
            }
            Ok(Json(TokenResponse {
                is_afk_channel: voice_grants::is_afk_channel(&state, channel_id).await,
                comeback_checked: params.automatic,
                ..TokenResponse::new(token, call)
            }))
        }
        // No SFU is a supported configuration, not a fault; say so plainly.
        Err(VoiceError::Unavailable) => Err(ApiError::NotConfigured(
            "this server has no voice configured",
        )),
        Err(VoiceError::Internal(err)) => Err(err.into()),
    }
}

#[derive(Deserialize)]
struct GoodbyeParams {
    /// The caller's card in an encrypted call.
    card_id: Option<String>,
    /// How long ago they hung up, for a goodbye that was held up on the way out.
    #[serde(default)]
    left_ms: u64,
}

/// Drops the caller's heartbeat after a clean leave, so the sweep never calls
/// the SFU about someone already gone. Authentication only: forgetting your
/// own liveness exposes nothing, and a revoked permission must not block
/// cleanup. Also cancels a ring the caller started. An app whose card was
/// replaced says goodbye to nothing: the call is on the member's other device.
async fn forget_heartbeat(
    Authed(ctx): Authed,
    parts: Parts,
    Path(channel_id): Path<String>,
    Query(params): Query<GoodbyeParams>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    if let Some(card) = params.card_id
        && voice_keys::is_replaced(&state, channel_id, ctx.user_id, &card)?
    {
        return Ok(StatusCode::NO_CONTENT);
    }
    if !state.store.is_bot(ctx.user_id).await? {
        voice_one_call::hang_up(&state, &ctx, channel_id, params.left_ms).await?;
    }
    let was_really_on_the_call = state.voice.say_goodbye(ctx.user_id, channel_id);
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

    // Before the SFU lets go: an app that missed the goodbye asks to come back at once.
    state
        .store
        .remove_from_call(target, channel_id, now_ms())
        .await?;
    voice_take_out::take_out_or_fail(&state, channel_id, target).await?;
    if let Err(err) = voice_move::record_kick(&state, ctx.user_id, target, channel_id).await {
        tracing::warn!(
            ?err,
            "voice kick done, but its history entry was not written"
        );
    }
    Ok(StatusCode::NO_CONTENT)
}
