// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Granting a role to a member and taking it back.

use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;

use super::super::AppState;
use super::super::error::ApiError;
use super::super::escalation::escalation_guard;
use super::super::extract::{Authed, enforce, require_manage_roles};
use super::super::joining::tell;
use super::super::messages::parse_uuid;
use super::super::role_ladder::{Ladder, hand_assignable};
use super::super::space_owner::turn_for;
use super::{TRIAL_ROLE_REFUSED, caller_granted, role_guard_error};
use crate::hub::Event;
use crate::ids::{RoleId, UserId};
use crate::permissions::Permissions;
use crate::ratelimit::Class;

/// Grants a role to a member. Idempotent. Refused if the role carries a
/// permission the caller does not themselves hold, since granting a role is
/// granting whatever it carries, and if the target is missing or a webhook.
pub(super) async fn assign(
    Authed(ctx): Authed,
    parts: Parts,
    Path((user_id, role_id)): Path<(String, String)>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    require_manage_roles(&state, ctx.user_id).await?;
    let (judging, turn) = turn_for(&state, &ctx).await?;
    require_manage_roles(&judging, ctx.user_id).await?;
    let user_id = UserId(parse_uuid(&user_id)?);
    let role_id = RoleId(parse_uuid(&role_id)?);

    let role = judging
        .store
        .role(role_id)
        .await?
        .ok_or(ApiError::NotFound("role not found"))?;
    hand_assignable(&role)?;
    let ladder = Ladder::of(&judging, ctx.user_id).await?;
    ladder.spare_owner(user_id)?;
    ladder.reach_role(role.position)?;
    escalation_guard(
        caller_granted(&judging, ctx.user_id).await?,
        role.permissions,
    )?;

    let target = judging
        .store
        .user_profile(user_id)
        .await?
        .ok_or(ApiError::NotFound("user not found"))?;
    if target.is_webhook {
        return Err(ApiError::BadRequest("a webhook holds no roles"));
    }

    if role.permissions.intersects(Permissions::TRIAL_FORBIDDEN)
        && judging.store.is_trial_account(user_id).await?
    {
        return Err(ApiError::ForbiddenBecause(TRIAL_ROLE_REFUSED));
    }

    let added = state.store.assign_role_in(turn, user_id, role_id).await?;
    let trusted = state
        .store
        .mark_role_given_by_hand(user_id, role_id, ctx.user_id)
        .await?;
    if added || trusted {
        let news = Event::MemberRoleChanged {
            user_id,
            role_id,
            granted: true,
            role_name: Some(role.name.clone()),
        };
        tell(&state, news).await;
    }
    Ok(StatusCode::NO_CONTENT)
}

/// Revokes a role from a member. Idempotent, and refused if it would leave
/// the deployment with no administrator.
///
/// Phrased symmetrically with [`assign`]: the same guard, against the same
/// role bits, before revoking rather than granting. A missing role skips the
/// check rather than 404ing, matching this route's existing idempotency -
/// there is nothing to revoke and so nothing to escalate.
pub(super) async fn unassign(
    Authed(ctx): Authed,
    parts: Parts,
    Path((user_id, role_id)): Path<(String, String)>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    require_manage_roles(&state, ctx.user_id).await?;
    let (judging, turn) = turn_for(&state, &ctx).await?;
    require_manage_roles(&judging, ctx.user_id).await?;
    let user_id = UserId(parse_uuid(&user_id)?);
    let role_id = RoleId(parse_uuid(&role_id)?);

    let role = judging.store.role(role_id).await?;
    if let Some(role) = &role {
        hand_assignable(role)?;
        let ladder = Ladder::of(&judging, ctx.user_id).await?;
        ladder.spare_owner(user_id)?;
        // Also what keeps a caller from dropping their own highest role.
        ladder.reach_role(role.position)?;
        escalation_guard(
            caller_granted(&judging, ctx.user_id).await?,
            role.permissions,
        )?;
    }

    match state.store.unassign_role_in(turn, user_id, role_id).await {
        Ok(removed) => {
            if removed {
                let news = Event::MemberRoleChanged {
                    user_id,
                    role_id,
                    granted: false,
                    role_name: role.map(|r| r.name),
                };
                tell(&state, news).await;
            }
            Ok(StatusCode::NO_CONTENT)
        }
        Err(guard_err) => Err(role_guard_error(guard_err)),
    }
}
