// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Making an invite.

use axum::extract::State;
use serde::Deserialize;

use super::{InviteAccess, InviteDto, dto, invite_access};
use crate::http::AppState;
use crate::http::error::ApiError;
use crate::http::extract::{Json, WRITE, require_manage_roles};
use crate::http::messages::parse_uuid;
use crate::http::participant::{Participant, require_not_timed_out};
use crate::http::role_ladder::{Ladder, hand_assignable};
use crate::http::space_owner::turn_for;
use crate::hub::Event;
use crate::ids::{ChannelId, RoleId, UserId};
use crate::permissions::Permissions;
use crate::store::{DM_CHANNEL_KIND, InviteTerms, now_ms};

#[derive(Deserialize)]
pub(super) struct CreateRequest {
    /// Null means unlimited.
    max_uses: Option<i64>,
    /// Unix milliseconds; null means it never expires.
    expires_at: Option<i64>,
    /// A role every account redeeming this code receives. Null grants none.
    #[serde(default)]
    role_grant: Option<String>,
    /// Return the caller's live invite with these limits instead of minting
    /// another; the "invite a friend" button sets it so a repeated click shares one code.
    #[serde(default)]
    reuse: bool,
    /// Let this code also create a passwordless trial account, when the space allows them.
    #[serde(default)]
    allow_trial: bool,
    /// The channel it is made for, one the caller sees. It lets people into the whole server.
    #[serde(default)]
    channel_id: Option<String>,
}

/// Resolves a requested role grant, refusing every way it could be an
/// escalation.
///
/// An invite that grants a role assigns that role to whoever redeems it, so it
/// is role assignment with a delay and must be gated exactly as `PUT
/// /members/{id}/roles/{id}` is: MANAGE_ROLES on top of CREATE_INVITE, the
/// role below the caller's own on the role ladder, and its permissions already
/// held by the caller. Without the bit check, CREATE_INVITE plus MANAGE_ROLES
/// would mint an administrator account for somebody holding neither bit.
async fn resolve_grant(state: &AppState, caller: UserId, raw: &str) -> Result<RoleId, ApiError> {
    let permissions = require_manage_roles(state, caller).await?;
    let role_id = RoleId(
        raw.parse::<uuid::Uuid>()
            .map_err(|_| ApiError::BadRequest("invalid role id"))?,
    );
    let role = state
        .store
        .role(role_id)
        .await?
        .ok_or(ApiError::NotFound("role not found"))?;
    hand_assignable(&role)?;
    Ladder::of(state, caller).await?.reach_role(role.position)?;
    if !permissions.contains(role.permissions) {
        return Err(ApiError::Forbidden);
    }
    Ok(role_id)
}

/// What a member without CREATE_INVITE gets when the request leaves it open,
/// and the most they may ask for.
const MEMBER_DEFAULT_USES: i64 = 1;
const MEMBER_DEFAULT_TTL_MS: i64 = 24 * 60 * 60 * 1000;
const MEMBER_MAX_USES: i64 = 10;
const MEMBER_MAX_TTL_MS: i64 = 7 * MEMBER_DEFAULT_TTL_MS;
const MEMBER_LIVE_INVITE_CAP: i64 = 20;

/// A channel of the server that the caller sees. One they do not and one that is not there answer
/// alike.
async fn seen_channel(state: &AppState, caller: UserId, raw: &str) -> Result<ChannelId, ApiError> {
    let id = ChannelId(parse_uuid(raw)?);
    let sees = state
        .store
        .has_permission(caller, id, Permissions::VIEW_CHANNEL)
        .await?;
    let channel = match sees {
        true => state.store.channel(id).await?,
        false => None,
    };
    let channel = channel.ok_or(ApiError::NotFound("channel not found"))?;
    if channel.kind == DM_CHANNEL_KIND || channel.is_thread() {
        return Err(ApiError::BadRequest(
            "an invite is for a channel of the server, not a thread or a conversation",
        ));
    }
    Ok(id)
}

/// Whether `user` may make the invite asked for as things are now: its uses and its expiry, and how
/// many live ones they may hold.
async fn limits(
    state: &AppState,
    user: UserId,
    req: &CreateRequest,
    now: i64,
) -> Result<(Option<i64>, Option<i64>, i64), ApiError> {
    if state.store.is_trial_account(user).await? {
        return Err(ApiError::ForbiddenBecause(
            "trial accounts cannot create invites",
        ));
    }
    let (access, _) = invite_access(state, user).await?;
    let member_only = matches!(access, InviteAccess::MemberOnly);
    if req.allow_trial && (member_only || req.role_grant.is_some()) {
        return Err(ApiError::Forbidden);
    }
    if req.max_uses.is_some_and(|max| max < 1) {
        return Err(ApiError::BadRequest("max_uses must be at least 1"));
    }
    if req.expires_at.is_some_and(|at| at <= now) {
        return Err(ApiError::BadRequest("expires_at must be in the future"));
    }
    if !member_only {
        return Ok((req.max_uses, req.expires_at, i64::MAX));
    }
    if req.role_grant.is_some() {
        return Err(ApiError::Forbidden);
    }
    let max_uses = req.max_uses.unwrap_or(MEMBER_DEFAULT_USES);
    let expires_at = req.expires_at.unwrap_or(now + MEMBER_DEFAULT_TTL_MS);
    if max_uses > MEMBER_MAX_USES || expires_at > now + MEMBER_MAX_TTL_MS {
        return Err(ApiError::BadRequest(
            "members can make invites of up to 10 uses and 7 days",
        ));
    }
    Ok((Some(max_uses), Some(expires_at), MEMBER_LIVE_INVITE_CAP))
}

/// Creates an invite. Requires CREATE_INVITE, or any membership while the
/// space allows members to invite, in which case it is single-use and
/// short-lived unless the request asks for something within the member caps.
/// A timed-out caller makes none, or a timeout could be sat out on a fresh account.
pub(super) async fn create(
    Participant(ctx): Participant<WRITE>,
    State(state): State<AppState>,
    Json(req): Json<CreateRequest>,
) -> Result<Json<InviteDto>, ApiError> {
    let now = now_ms();
    // Judged once without the turn, so a refusal never holds it, and again inside.
    limits(&state, ctx.user_id, &req, now).await?;
    let (judging, turn) = turn_for(&state, &ctx).await?;
    require_not_timed_out(&judging, ctx.user_id).await?;
    let (max_uses, expires_at, cap) = limits(&judging, ctx.user_id, &req, now).await?;
    let terms = InviteTerms {
        max_uses,
        expires_at,
        role_grant: match req.role_grant.as_deref() {
            Some(raw) => Some(resolve_grant(&judging, ctx.user_id, raw).await?),
            None => None,
        },
        allow_trial: req.allow_trial,
        channel_id: match req.channel_id.as_deref() {
            Some(raw) => Some(seen_channel(&judging, ctx.user_id, raw).await?),
            None => None,
        },
    };
    let store = &state.store;
    let made = if req.reuse && terms.role_grant.is_none() && !req.allow_trial {
        let found = store.live_or_new_invite_in(turn, ctx.user_id, terms, cap);
        found.await?
    } else {
        let made = store.create_invite_capped_in(turn, ctx.user_id, terms, cap);
        made.await?.map(|made| (made, true))
    };
    let (invite, is_new) = made.ok_or(ApiError::BadRequest(
        "revoke an invite before making another",
    ))?;
    if is_new {
        state.hub.publish(Event::InviteCreated {
            code: invite.code.clone(),
        });
    }
    Ok(Json(dto(invite, now_ms())))
}
