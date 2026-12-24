// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Moderating a member short of deleting their account: a timeout that lapses
//! on its own, and a removal that does not.
//!
//! Both are deployment-wide, so both gate on
//! [`crate::store::Store::base_permissions`] rather than on a channel, and
//! both use a permission bit that already existed and had never been spent:
//! KICK_MEMBERS for the temporary act (the voice-room eviction already reads
//! it as "put them out of where they are for now") and BAN_MEMBERS for the
//! durable one.
//!
//! On top of the bit, two rules: you may only moderate somebody whose granted
//! permissions yours already contain, and who stands below you on the role
//! ladder ([`super::role_ladder`]). The first reads *granted* permissions so
//! that timing somebody out cannot itself be what makes them look junior
//! enough to time out again.

use super::space_owner::turn_for;
use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::middleware::from_fn;
use axum::routing::{delete, get, put};
use futures_util::stream::{self, StreamExt};
use serde::{Deserialize, Serialize};

use super::AppState;
use super::error::ApiError;
use super::escalation::escalation_guard;
use super::extract::{Authed, AuthedLimited, Bytes, Json, WRITE, enforce};
use super::messages::parse_uuid;
use super::post_commit::run_to_completion;
use super::role_ladder::Ladder;
use super::safety::validate_reason;
use super::voice::voice_ring::finish_call;
use crate::hub::Event;
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::store::{
    Channel, DeleteAccountError, MAX_TIMEOUT_MS, RemoveMemberError, SpaceRemoval, TimeoutError,
    now_ms,
};
use crate::voice::VoiceError;

pub(super) mod deleted_account;
pub(super) mod member_activity;
pub(super) mod member_last_online;
pub(super) mod member_nicknames;
pub(super) mod members_bulk;
pub(super) mod members_list;

const BODY_LIMIT: usize = 4 * 1024;

/// The member moderation routes, mounted by [`super::router`].
pub fn routes() -> Router<AppState> {
    Router::new()
        .route(
            "/members/{user_id}/timeout",
            put(apply_timeout)
                .layer(from_fn(run_to_completion))
                .delete(lift_timeout),
        )
        .route(
            "/members/{user_id}/removal",
            put(remove_member)
                .layer(from_fn(run_to_completion))
                .delete(restore_member),
        )
        .route("/members/removed", get(list_removed))
        .route(
            "/members/{user_id}/account",
            delete(delete_member_account).layer(from_fn(run_to_completion)),
        )
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

// --- Wire types ---

#[derive(Deserialize)]
struct TimeoutRequest {
    /// How long from now, in seconds. The deadline is computed server-side so
    /// a client with a skewed clock cannot ask for one that has already
    /// passed, or for one decades out.
    duration_seconds: i64,
    reason: Option<String>,
    /// Refuse with a conflict when the member is already timed out.
    #[serde(default)]
    only_if_none: bool,
}

#[derive(Serialize)]
struct TimeoutDto {
    user_id: String,
    until: i64,
}

#[derive(Default, Deserialize)]
struct RemovalRequest {
    reason: Option<String>,
}

#[derive(Serialize)]
struct RemovalDto {
    user_id: String,
    username: String,
    display_name: String,
    reason: Option<String>,
    removed_by: Option<String>,
    removed_at: i64,
    /// The invite this member registered through, or `null` if they had none or the caller
    /// may not read it; see [`list_removed`].
    invite_code: Option<String>,
}

impl From<SpaceRemoval> for RemovalDto {
    fn from(removal: SpaceRemoval) -> Self {
        Self {
            user_id: removal.user_id.to_string(),
            username: removal.username,
            display_name: removal.display_name,
            reason: removal.reason,
            removed_by: removal.removed_by.map(|id| id.to_string()),
            removed_at: removal.removed_at,
            invite_code: removal.invite_code,
        }
    }
}

impl From<TimeoutError> for ApiError {
    fn from(err: TimeoutError) -> Self {
        match err {
            TimeoutError::UserNotFound => ApiError::NotFound("no such member"),
            TimeoutError::AlreadyTimedOut => ApiError::Conflict("that member is already timed out"),
            TimeoutError::Internal(err) => err.into(),
        }
    }
}

// --- Handlers ---

/// Times a member out for `duration_seconds`, replacing any timeout already
/// on them. Requires KICK_MEMBERS.
///
/// Evicts them from every voice room afterwards, because a LiveKit token is a
/// bearer credential this server cannot revoke: taking SPEAK away stops the
/// *next* token being useful and does nothing at all about the call they are
/// in right now. `voice.rs`'s own `kick` records the same thing. A failure to
/// reach the SFU is logged rather than failing the request - the timeout has
/// already committed, and reporting it as failed would invite a retry that
/// re-times-out somebody who is already timed out.
async fn apply_timeout(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(user_id): Path<String>,
    State(state): State<AppState>,
    Json(req): Json<TimeoutRequest>,
) -> Result<Json<TimeoutDto>, ApiError> {
    let target = UserId(parse_uuid(&user_id)?);
    require(&state, ctx.user_id, Permissions::KICK_MEMBERS).await?;
    let (judging, turn) = turn_for(&state, &ctx).await?;
    authorize(&judging, ctx.user_id, target, Permissions::KICK_MEMBERS).await?;

    if req.duration_seconds <= 0 {
        return Err(ApiError::BadRequest("duration must be positive"));
    }
    let duration_ms = req
        .duration_seconds
        .checked_mul(1000)
        .filter(|ms| *ms <= MAX_TIMEOUT_MS)
        .ok_or(ApiError::BadRequest("duration is longer than 28 days"))?;
    let until = now_ms() + duration_ms;

    let reason = validate_reason(req.reason.as_deref(), false)?;
    let applied = state
        .store
        .apply_member_timeout_in(
            turn,
            target,
            until,
            reason.as_deref(),
            ctx.user_id,
            req.only_if_none,
        )
        .await?;
    if applied.changed {
        state.hub.publish(Event::MemberTimeoutChanged {
            user_id: target,
            until: Some(applied.until),
        });
    }
    // A replay re-evicts too: the first attempt may have died before the SFU call finished.
    evict_from_voice(&state, target).await;

    Ok(Json(TimeoutDto {
        user_id: target.to_string(),
        until: applied.until,
    }))
}

/// Lifts a timeout. Requires KICK_MEMBERS. Idempotent: lifting one that
/// already expired or never existed still leaves the member able to speak,
/// which is what the caller asked for.
async fn lift_timeout(
    Authed(ctx): Authed,
    parts: Parts,
    Path(user_id): Path<String>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    let target = UserId(parse_uuid(&user_id)?);
    require(&state, ctx.user_id, Permissions::KICK_MEMBERS).await?;
    let (judging, turn) = turn_for(&state, &ctx).await?;
    authorize(&judging, ctx.user_id, target, Permissions::KICK_MEMBERS).await?;

    if state
        .store
        .clear_member_timeout_in(turn, target, ctx.user_id)
        .await?
    {
        state.hub.publish(Event::MemberTimeoutChanged {
            user_id: target,
            until: None,
        });
    }
    Ok(StatusCode::NO_CONTENT)
}

/// An empty body means no reason; anything else must be a `RemovalRequest`.
fn removal_request(body: &[u8]) -> Result<RemovalRequest, ApiError> {
    if body.iter().all(u8::is_ascii_whitespace) {
        return Ok(RemovalRequest::default());
    }
    serde_json::from_slice(body).map_err(|_| ApiError::BadRequest("the body must be a JSON object"))
}

/// Removes a member from the Space. Requires BAN_MEMBERS.
///
/// Everything they wrote stays and stays attributed to them; this revokes
/// access, and anonymizing content is what deleting an account does instead.
/// See the `space_removals` migration for why this has to be durable rather
/// than a one-off session revocation.
async fn remove_member(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(user_id): Path<String>,
    State(state): State<AppState>,
    Bytes(body): Bytes,
) -> Result<StatusCode, ApiError> {
    let req = removal_request(&body)?;
    let target = UserId(parse_uuid(&user_id)?);
    require(&state, ctx.user_id, Permissions::BAN_MEMBERS).await?;
    let (judging, turn) = turn_for(&state, &ctx).await?;
    authorize(&judging, ctx.user_id, target, Permissions::BAN_MEMBERS).await?;

    let reason = validate_reason(req.reason.as_deref(), false)?;
    match state
        .store
        .apply_removal_in(turn, target, ctx.user_id, reason.as_deref())
        .await
    {
        Ok(Some(revoked)) => super::session_revocation::sessions_revoked_by_id(&state, revoked),
        Ok(None) => {
            // A replay repeats the side effects that may not have finished the first time.
            super::session_revocation::account_sessions_revoked(&state, target, None);
            announce_member_gone(&state, target, false).await;
            return Ok(StatusCode::NO_CONTENT);
        }
        Err(RemoveMemberError::UserNotFound) => return Err(ApiError::NotFound("no such member")),
        Err(RemoveMemberError::LastAdministrator) => {
            return Err(ApiError::Conflict(
                "the last administrator cannot be removed",
            ));
        }
        Err(RemoveMemberError::Internal(err)) => return Err(err.into()),
    }

    super::session_revocation::account_sessions_revoked(&state, target, None);
    announce_member_gone(&state, target, false).await;
    Ok(StatusCode::NO_CONTENT)
}

/// What every way of a member leaving owes the rest of the deployment: a live
/// `MemberRemoved` (`deleted` for an account deletion), and eviction from voice.
pub(in crate::http) async fn announce_member_gone(state: &AppState, target: UserId, deleted: bool) {
    state.hub.publish(Event::MemberRemoved {
        user_id: target,
        deleted,
    });
    evict_from_voice(state, target).await;
}

/// Lets a removed member back in. Requires BAN_MEMBERS. Restoring one who is
/// not removed is a no-op success, so the client's replay of an undo succeeds.
///
/// A removed member keeps their roles, so this is gated like the removal itself.
async fn restore_member(
    Authed(ctx): Authed,
    parts: Parts,
    Path(user_id): Path<String>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    let target = UserId(parse_uuid(&user_id)?);
    require(&state, ctx.user_id, Permissions::BAN_MEMBERS).await?;
    let (judging, turn) = turn_for(&state, &ctx).await?;
    authorize(&judging, ctx.user_id, target, Permissions::BAN_MEMBERS).await?;

    if state
        .store
        .restore_to_space_in(turn, target, ctx.user_id)
        .await?
    {
        state.hub.publish(Event::MemberRestored(target));
    }
    Ok(StatusCode::NO_CONTENT)
}

/// Deletes somebody else's account outright, the way they could delete their
/// own: personal data purged, authored content anonymized, the user
/// tombstoned, every session revoked, and the username freed for reuse.
///
/// Requires ADMINISTRATOR rather than BAN_MEMBERS, and deliberately so.
/// Removing a member takes their access away and is undone by
/// [`restore_member`]; this cannot be undone by anything. The two are not the
/// same power and must not share a permission.
///
/// Self-deletion keeps its own route (`DELETE /account`): a person deleting
/// their own account is not a moderation act, and routing it through here
/// would mean an administrator could not leave without another administrator
/// to do it for them.
///
/// The tombstone is what makes a removed account stop being listed:
/// [`Store::list_removals`] already skips deleted users, so nothing has to
/// clear the removal row, and the moderation record of it survives.
async fn delete_member_account(
    Authed(ctx): Authed,
    parts: Parts,
    Path(user_id): Path<String>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    let target = UserId(parse_uuid(&user_id)?);
    require(&state, ctx.user_id, Permissions::ADMINISTRATOR).await?;
    let (judging, turn) = turn_for(&state, &ctx).await?;
    require(&judging, ctx.user_id, Permissions::ADMINISTRATOR).await?;

    if target == ctx.user_id {
        return Err(ApiError::BadRequest(
            "delete your own account with DELETE /account",
        ));
    }
    Ladder::of(&judging, ctx.user_id)
        .await?
        .reach_member(&judging, target)
        .await?;

    let closed = match state
        .store
        .close_account_for_deletion_in(turn, target, Some(ctx.user_id))
        .await
    {
        Ok(closed) => closed,
        Err(DeleteAccountError::WouldStrandDeployment) => {
            return Err(ApiError::Conflict(
                "that is the only administrator; appoint another before deleting it",
            ));
        }
        Err(DeleteAccountError::UserNotFound) => return Ok(StatusCode::NO_CONTENT),
        Err(DeleteAccountError::Internal(e)) => return Err(e.into()),
    };
    deleted_account::finish_closed_account(&state, target, closed).await;
    Ok(StatusCode::NO_CONTENT)
}

/// Every removal in force. Requires BAN_MEMBERS, because this is the only
/// place a removed member is still nameable - the member list drops them.
///
/// The `invite_code` on each entry shows only as the member list shows it, through
/// [`super::invites::code_reader_scope`]: the code is redeemable for the role it grants.
/// The removal itself stays visible to any BAN_MEMBERS holder.
async fn list_removed(
    Authed(ctx): Authed,
    parts: Parts,
    State(state): State<AppState>,
) -> Result<Json<Vec<RemovalDto>>, ApiError> {
    // AuthedRead, not Write: a plain list query, not a mutation.
    enforce(&state, &parts, Some(&ctx), Class::AuthedRead)?;
    require(&state, ctx.user_id, Permissions::BAN_MEMBERS).await?;

    let removals = state.store.list_removals().await?;
    let readable = match super::invites::code_reader_scope(&state, ctx.user_id).await? {
        Some(scope) => {
            let codes: Vec<String> = removals
                .iter()
                .filter_map(|removal| removal.invite_code.clone())
                .collect();
            state.store.invite_codes_within(&codes, scope).await?
        }
        None => Default::default(),
    };
    Ok(Json(
        removals
            .into_iter()
            .map(|removal| {
                let mut dto = RemovalDto::from(removal);
                dto.invite_code = dto.invite_code.filter(|code| readable.contains(code));
                dto
            })
            .collect(),
    ))
}

// --- Guards ---

/// The caller holds `needed` deployment-wide.
pub(super) async fn require(
    state: &AppState,
    caller: UserId,
    needed: Permissions,
) -> Result<(), ApiError> {
    super::extract::require_base_permission(state, caller, needed)
        .await
        .map(drop)
}

/// [`require`], plus the rules that apply when the act has a target: it is
/// not yourself, their granted bits are within yours, and they rank below you
/// on the role ladder.
///
/// Refusing self-moderation is not politeness. Timing yourself out would take
/// away the ability to lift it only if KICK_MEMBERS were among the masked
/// bits, which it is not - but removing yourself really would strand the
/// account, and one rule covering both is easier to keep true than two.
pub(super) async fn authorize(
    state: &AppState,
    caller: UserId,
    target: UserId,
    needed: Permissions,
) -> Result<(), ApiError> {
    if caller == target {
        return Err(ApiError::BadRequest("you cannot moderate yourself"));
    }
    require(state, caller, needed).await?;

    let caller_granted = state.store.granted_base_permissions(caller).await?;
    let target_granted = state.store.granted_base_permissions(target).await?;
    escalation_guard(caller_granted, target_granted)?;
    Ladder::of(state, caller)
        .await?
        .reach_member(state, target)
        .await
}

/// Drops a member from every voice room they could currently be connected
/// to, best effort: every `voice`-kind channel, shared by the whole
/// deployment, plus every DM they are a party to. A DM call is a room the
/// same way a voice channel is - `store/dms.rs`'s own `DM_BASE` grants
/// `CONNECT` and `SPEAK` there - so this routine's whole reason to exist
/// (a LiveKit token is a bearer credential nothing else can revoke) applies
/// to it identically. It did not, until this fixed it: `evict_from_voice`
/// was written three days before a DM channel could hold a call at all, and
/// nothing revisited it once one could, so a removed or timed-out member
/// stayed on a DM call with a third party they had just lost every other
/// right to reach.
///
/// Best effort on purpose: the moderation act itself has already committed,
/// and there is nothing useful a caller could do with a failure here that
/// retrying the whole request would not do worse.
pub(super) async fn evict_from_voice(state: &AppState, target: UserId) {
    let Some(rooms) = voice_room_ids(state).await else {
        return;
    };
    evict_from_rooms(state, target, &rooms).await;
}

/// Every deployment-wide voice room, or `None` if they could not be listed.
///
/// Split from [`evict_from_voice`] so the bulk path reads this once for a
/// whole batch instead of once per member: the list is the same for all of
/// them, and re-reading it sixty-four times is sixty-three queries answering
/// a question already answered.
pub(super) async fn voice_room_ids(state: &AppState) -> Option<Vec<ChannelId>> {
    match state.store.list_channels().await {
        Ok(channels) => Some(
            channels
                .into_iter()
                .filter(Channel::call_kind)
                .map(|c| c.id)
                .collect(),
        ),
        Err(err) => {
            tracing::warn!(%err, "could not list channels to evict a moderated member");
            None
        }
    }
}

/// How many of one member's rooms are swept at once; the bulk path multiplies it by its own bound.
const ROOM_EVICT_CONCURRENCY: usize = 4;

/// Drops one member from [voice_rooms] and from every DM they are party to.
///
/// The DM half stays per member because it is per member; only the shared
/// voice rooms are hoisted.
pub(super) async fn evict_from_rooms(state: &AppState, target: UserId, voice_rooms: &[ChannelId]) {
    // Every DM, hidden ones included: see dm_channel_ids_for_user for why the sidebar list will not do.
    let dm_channel_ids = match state.store.dm_channel_ids_for_user(target).await {
        Ok(ids) => ids,
        Err(err) => {
            tracing::warn!(%err, "could not list a moderated member's DMs to evict them from");
            Vec::new()
        }
    };
    let rooms = voice_rooms.iter().copied().chain(dm_channel_ids);
    stream::iter(rooms)
        .for_each_concurrent(ROOM_EVICT_CONCURRENCY, |channel_id| async move {
            match state.voice.remove_participant(channel_id, target).await {
                Ok(()) => finish_call(state, channel_id).await,
                // No SFU configured at all: there is no call to evict anyone from.
                Err(VoiceError::Unavailable) => {}
                Err(VoiceError::Internal(err)) => {
                    tracing::warn!(%err, "could not evict a moderated member from voice");
                }
            }
        })
        .await;
}
