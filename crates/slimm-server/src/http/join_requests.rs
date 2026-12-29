// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who waits to be let in, for the people with KICK_MEMBERS, and their two answers.

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::routing::{get, post};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::AppState;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json, Query, WRITE};
use super::members::{authorize, require};
use super::messages::parse_uuid;
use super::role_ladder::Ladder;
use super::safety::validate_reason;
use super::space_owner::turn_for;
use super::{joining, session_revocation};
use crate::ids::UserId;
use crate::permissions::Permissions;
use crate::store::{
    Declined, DeleteAccountError, JoinRequest, PowerRole, Removal, RemoveMemberError,
};

const BODY_LIMIT: usize = 16 * 1024;
const PAGE: i64 = 50;
const LARGEST_PAGE: i64 = 100;
const ROLE_NEEDED: ApiError = ApiError::Coded {
    status: StatusCode::FORBIDDEN,
    message: "their invite brings a role that only somebody who may give it can let in",
    code: "join_role_needed",
};
const ALREADY_IN: ApiError = ApiError::Coded {
    status: StatusCode::CONFLICT,
    message: "somebody let them in already",
    code: "join_already_in",
};

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/join/requests", get(list))
        .route("/join/requests/{user_id}/accept", post(accept))
        .route("/join/requests/{user_id}/decline", post(decline))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Deserialize)]
struct PageQuery {
    after: Option<String>,
    limit: Option<i64>,
}

#[derive(Serialize)]
struct PageDto {
    requests: Vec<RequestDto>,
    total: i64,
    next: Option<String>,
}

#[derive(Serialize)]
struct RequestDto {
    user_id: String,
    username: String,
    display_name: String,
    since: i64,
    expires_at: Option<i64>,
    reasons: Vec<&'static str>,
    is_trial: bool,
    invited_by: Option<String>,
    powerful_role: Option<String>,
    can_accept: bool,
}

impl RequestDto {
    /// `powers` are the roles over others that `request` would come in with, highest first.
    fn new(request: JoinRequest, powers: &[&PowerRole], giver: &Giver) -> Self {
        Self {
            user_id: request.user_id.to_string(),
            username: request.username,
            display_name: request.display_name,
            since: request.since,
            expires_at: request.expires_at,
            reasons: request.reasons.iter().map(|r| r.as_str()).collect(),
            is_trial: request.is_trial,
            invited_by: request.invited_by,
            powerful_role: powers.first().map(|role| role.name.clone()),
            can_accept: powers.iter().all(|role| giver.may_give(role)),
        }
    }
}

/// Where somebody stands for giving a role by hand, which letting in its holder comes to.
struct Giver {
    ladder: Ladder,
    rights: Permissions,
}

impl Giver {
    async fn of(state: &AppState, caller: UserId) -> Result<Self, ApiError> {
        Ok(Self {
            ladder: Ladder::of(state, caller).await?,
            rights: state.store.base_permissions(caller).await?,
        })
    }

    fn may_give(&self, role: &PowerRole) -> bool {
        self.rights
            .contains(Permissions::MANAGE_ROLES.union(role.permissions))
            && self.ladder.reach_role(role.position).is_ok()
    }
}

fn parse_cursor(raw: &str) -> Option<(i64, UserId)> {
    let (since, user) = raw.split_once('.')?;
    Some((since.parse().ok()?, UserId(Uuid::parse_str(user).ok()?)))
}

async fn list(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
    Query(page): Query<PageQuery>,
) -> Result<Json<PageDto>, ApiError> {
    require(&state, ctx.user_id, Permissions::KICK_MEMBERS).await?;
    let after = page
        .after
        .as_deref()
        .map(|raw| parse_cursor(raw).ok_or(ApiError::BadRequest("after is not valid")))
        .transpose()?;
    let limit = page.limit.unwrap_or(PAGE);
    if !(1..=LARGEST_PAGE).contains(&limit) {
        return Err(ApiError::BadRequest("limit must be between 1 and 100"));
    }
    let mut waiting = state.store.join_requests(after, limit + 1).await?;
    let has_more = waiting.len() as i64 > limit;
    waiting.truncate(limit as usize);
    let next = waiting.last().filter(|_| has_more);
    let next = next.map(|last| format!("{}.{}", last.since, last.user_id));
    let people: Vec<UserId> = waiting.iter().map(|request| request.user_id).collect();
    let powers = state.store.power_roles_of(&people).await?;
    let giver = Giver::of(&state, ctx.user_id).await?;
    let described = |request: JoinRequest| {
        let own = powers.iter().filter(|role| role.user_id == request.user_id);
        let own: Vec<&PowerRole> = own.collect();
        RequestDto::new(request, &own, &giver)
    };
    Ok(Json(PageDto {
        next,
        total: state.store.join_request_count().await?,
        requests: waiting.into_iter().map(described).collect(),
    }))
}

async fn accept(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(user_id): Path<String>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    let target = UserId(parse_uuid(&user_id)?);
    require(&state, ctx.user_id, Permissions::KICK_MEMBERS).await?;
    let (judging, turn) = turn_for(&state, &ctx).await?;
    require(&judging, ctx.user_id, Permissions::KICK_MEMBERS).await?;
    if judging.store.is_held(target).await? {
        let powers = judging.store.power_roles_of(&[target]).await?;
        let giver = Giver::of(&judging, ctx.user_id).await?;
        if !powers.iter().all(|role| giver.may_give(role)) {
            return Err(ROLE_NEEDED);
        }
    }
    let accepted = state.store.accept_join_request(turn, target, ctx.user_id);
    match accepted.await? {
        Some(true) => {
            joining::let_in(&state, &[target]).await;
            crate::join_notice::tell_let_in(&state, vec![target]).await;
        }
        Some(false) => {}
        None => return Err(ApiError::NotFound("that account is gone")),
    }
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
struct DeclineRequest {
    #[serde(default)]
    ban: bool,
    #[serde(default)]
    reason: Option<String>,
}

async fn decline(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(user_id): Path<String>,
    State(state): State<AppState>,
    Json(body): Json<DeclineRequest>,
) -> Result<StatusCode, ApiError> {
    let target = UserId(parse_uuid(&user_id)?);
    let needed = match body.ban {
        true => Permissions::KICK_MEMBERS.union(Permissions::BAN_MEMBERS),
        false => Permissions::KICK_MEMBERS,
    };
    let reason = validate_reason(body.reason.as_deref(), false)?;
    require(&state, ctx.user_id, needed).await?;
    state.store.discord_key().await?;
    let (judging, turn) = turn_for(&state, &ctx).await?;
    authorize(&judging, ctx.user_id, target, needed).await?;
    if body.ban {
        if !judging.store.is_held(target).await? {
            return match judging.store.is_member(target).await? {
                true => Err(ALREADY_IN),
                false => Ok(StatusCode::NO_CONTENT),
            };
        }
        let removal = Removal {
            by: ctx.user_id,
            reason: reason.as_deref(),
            may_return: false,
        };
        match state.store.apply_removal_in(turn, target, removal).await {
            Ok(revoked) => {
                session_revocation::sessions_revoked_by_id(&state, revoked.unwrap_or_default());
            }
            Err(RemoveMemberError::UserNotFound) => return Ok(StatusCode::NO_CONTENT),
            Err(RemoveMemberError::LastAdministrator) => return Err(ApiError::Internal),
            Err(RemoveMemberError::Internal(err)) => return Err(err.into()),
        }
        session_revocation::account_sessions_revoked(&state, target, None);
        super::members::announce_member_gone(&state, target, false).await;
        return Ok(StatusCode::NO_CONTENT);
    }
    let declined = state
        .store
        .decline_join_request(turn, target, ctx.user_id, reason.as_deref());
    match declined.await {
        Ok(Declined::Closed(closed)) => {
            super::members::deleted_account::finish_closed_account(&state, target, closed).await;
            Ok(StatusCode::NO_CONTENT)
        }
        Ok(Declined::AlreadyIn) => Err(ALREADY_IN),
        Ok(Declined::Gone) => Ok(StatusCode::NO_CONTENT),
        Err(DeleteAccountError::Internal(err)) => Err(err.into()),
        Err(_) => Err(ApiError::Internal),
    }
}

/// Deletes the accounts that waited too long at `now`, answering how many.
pub async fn close_overdue(state: &AppState, now: i64) -> usize {
    close_each_overdue(state, now).await.0
}

/// [`close_overdue`], also answering whether every one that was due is gone now.
pub(super) async fn close_each_overdue(state: &AppState, now: i64) -> (usize, bool) {
    let overdue = match state.store.overdue_join_requests(now).await {
        Ok(overdue) => overdue,
        Err(err) => {
            tracing::warn!(error = %err, "could not list the accounts that waited too long");
            return (0, false);
        }
    };
    let (mut closed_count, mut all_gone) = (0, true);
    for user in overdue {
        match state.store.close_overdue_join_request(user, now).await {
            Ok(None) => {}
            Ok(Some(closed)) => {
                super::members::deleted_account::finish_closed_account(state, user, closed).await;
                closed_count += 1;
            }
            Err(err) => {
                all_gone = false;
                tracing::warn!(?err, "could not delete an account that waited too long");
            }
        }
    }
    (closed_count, all_gone)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_cursor_reads_back_and_anything_else_is_refused() {
        let user = UserId::generate();
        assert_eq!(parse_cursor(&format!("17.{user}")), Some((17, user)));
        for raw in ["", "17", "x.y", "17.", ".17"] {
            assert_eq!(parse_cursor(raw), None, "{raw}");
        }
    }
}
