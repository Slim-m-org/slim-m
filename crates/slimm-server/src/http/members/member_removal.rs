// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Putting a member out: for good, or as a kick that their next sign-in ends.

use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::routing::{get, put};
use axum::{Extension, Router};
use serde::{Deserialize, Serialize};

use super::super::AppState;
use super::super::error::ApiError;
use super::super::extract::{Authed, AuthedLimited, Bytes, Json, WRITE, enforce};
use super::super::joining::tell;
use super::super::messages::parse_uuid;
use super::super::safety::validate_reason;
use super::super::session_revocation;
use super::super::space_owner::turn_for;
use super::removed_messages::{self, AtOnce, Booked};
use super::{BODY_LIMIT, announce_member_gone, authorize, require};
use crate::hub::Event;
use crate::ids::UserId;
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::store::{Removal, RemoveMemberError, SpaceRemoval, now_ms};

/// A week: past that it is history other people have built on.
const MAX_DELETE_SECONDS: i64 = 7 * 24 * 60 * 60;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route(
            "/members/{user_id}/removal",
            put(remove_member).delete(restore_member),
        )
        .route("/members/removed", get(list_removed))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Default, Deserialize)]
#[serde(default)]
pub(super) struct RemovalRequest {
    reason: Option<String>,
    /// A kick: see [`Removal::may_return`].
    may_return: bool,
    /// How far back what they wrote goes too, outside private conversations.
    delete_messages_seconds: i64,
}

impl RemovalRequest {
    /// Kicking is the lighter act and has the lighter permission. Taking along what they wrote
    /// reaches into every channel, so that needs the heavier one either way.
    pub(super) fn needed(&self) -> Permissions {
        let act = match self.may_return {
            true => Permissions::KICK_MEMBERS,
            false => Permissions::BAN_MEMBERS,
        };
        match self.delete_messages_seconds {
            0 => act,
            _ => act.union(Permissions::BAN_MEMBERS),
        }
    }

    /// The same request with its reason checked and its reach within bounds.
    pub(super) fn checked(self) -> Result<Self, ApiError> {
        if !(0..=MAX_DELETE_SECONDS).contains(&self.delete_messages_seconds) {
            return Err(ApiError::BadRequest(
                "delete_messages_seconds must be between 0 and 604800",
            ));
        }
        let reason = validate_reason(self.reason.as_deref(), false)?;
        Ok(Self { reason, ..self })
    }

    pub(super) fn by(&self, moderator: UserId) -> Removal<'_> {
        Removal {
            by: moderator,
            reason: self.reason.as_deref(),
            may_return: self.may_return,
        }
    }

    /// The invites that go with `targets`, asked before they are gone. A kick leaves them.
    pub(super) async fn invites_lost(
        &self,
        state: &AppState,
        targets: &[UserId],
    ) -> Result<Vec<Event>, ApiError> {
        if self.may_return {
            return Ok(Vec::new());
        }
        let codes = state.store.invites_made_by(targets).await?;
        let ended = codes.into_iter().map(|code| Event::InviteEnded { code });
        Ok(ended.collect())
    }

    /// Room for what of the messages does not go at once, or a refusal before anybody is removed.
    pub(super) fn places(
        &self,
        moderator: UserId,
        targets: &[UserId],
    ) -> Result<Option<Booked>, ApiError> {
        match self.delete_messages_seconds {
            0 => Ok(None),
            _ => Booked::new(moderator, targets).map(Some),
        }
    }

    /// Deletes what `targets` wrote within the time asked for before `removed`; see
    /// [`removed_messages`].
    pub(super) async fn clear_messages(
        &self,
        state: &AppState,
        (moderator, removed): (UserId, i64),
        targets: &[UserId],
        (places, at_once): (Option<Booked>, AtOnce),
    ) -> Result<(), ApiError> {
        let Some(places) = places else {
            return Ok(());
        };
        let window = (removed - self.delete_messages_seconds * 1000, removed);
        removed_messages::clear(state, (moderator, window), targets, (places, at_once)).await
    }
}

#[derive(Serialize)]
struct RemovalDto {
    user_id: String,
    username: String,
    display_name: String,
    reason: Option<String>,
    removed_by: Option<String>,
    removed_at: i64,
    /// A kick, which ends when they sign in again.
    may_return: bool,
    /// The account is gone already, so there is only its ban to lift.
    account_deleted: bool,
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
            may_return: removal.may_return,
            account_deleted: removal.account_deleted,
            invite_code: removal.invite_code,
        }
    }
}

/// An empty body means no reason; anything else must be a `RemovalRequest`.
fn removal_request(body: &[u8]) -> Result<RemovalRequest, ApiError> {
    if body.iter().all(u8::is_ascii_whitespace) {
        return Ok(RemovalRequest::default());
    }
    serde_json::from_slice(body).map_err(|_| ApiError::BadRequest("the body must be a JSON object"))
}

/// Removes a member from the Space, for good (BAN_MEMBERS) or until they sign
/// in again (KICK_MEMBERS).
///
/// What they wrote stays unless the request says otherwise, and stays attributed to them; this
/// revokes access, and anonymizing content is what deleting an account does instead.
/// See the `space_removals` migration for why this has to be durable rather
/// than a one-off session revocation.
async fn remove_member(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(user_id): Path<String>,
    State(state): State<AppState>,
    at_once: Option<Extension<AtOnce>>,
    Bytes(body): Bytes,
) -> Result<StatusCode, ApiError> {
    let req = removal_request(&body)?;
    let at_once = at_once
        .map(|Extension(at_once)| at_once)
        .unwrap_or_default();
    let target = UserId(parse_uuid(&user_id)?);
    require(&state, ctx.user_id, req.needed()).await?;
    let (judging, turn) = turn_for(&state, &ctx).await?;
    authorize(&judging, ctx.user_id, target, req.needed()).await?;

    let req = req.checked()?;
    let places = req.places(ctx.user_id, &[target])?;
    let invites = req.invites_lost(&judging, &[target]).await?;
    let removal = req.by(ctx.user_id);
    match state.store.apply_removal_in(turn, target, removal).await {
        Ok(Some(revoked)) => session_revocation::sessions_revoked_by_id(&state, revoked),
        // A replay repeats the side effects that may not have finished the first time.
        Ok(None) => {}
        Err(RemoveMemberError::UserNotFound) => return Err(ApiError::NotFound("no such member")),
        Err(RemoveMemberError::LastAdministrator) => {
            return Err(ApiError::Conflict(
                "the last administrator cannot be removed",
            ));
        }
        Err(RemoveMemberError::Internal(err)) => return Err(err.into()),
    }
    let removed = now_ms();

    session_revocation::account_sessions_revoked(&state, target, None);
    announce_member_gone(&state, target, false).await;
    for ended in invites {
        state.hub.publish(ended);
    }
    req.clear_messages(&state, (ctx.user_id, removed), &[target], (places, at_once))
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Keeps out somebody who was banned on Discord, in the name of whoever chose that bans follow.
/// False when they stay: nobody loses an administrator because of a click on Discord.
pub(crate) async fn removed_by_discord(
    state: &AppState,
    target: UserId,
    removal: Removal<'_>,
) -> anyhow::Result<bool> {
    let rights = state.store.base_permissions(target).await?;
    if rights.contains(Permissions::ADMINISTRATOR) || target == removal.by {
        return Ok(false);
    }
    match state.store.apply_removal(target, removal).await {
        Ok(Some(revoked)) => session_revocation::sessions_revoked_by_id(state, revoked),
        Ok(None) => return Ok(true),
        Err(RemoveMemberError::UserNotFound | RemoveMemberError::LastAdministrator) => {
            return Ok(false);
        }
        Err(RemoveMemberError::Internal(err)) => return Err(err),
    }
    session_revocation::account_sessions_revoked(state, target, None);
    announce_member_gone(state, target, false).await;
    Ok(true)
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

    let lifted = state.store.lift_removal_in(turn, target, ctx.user_id);
    let lifted = lifted.await?;
    match lifted.as_ref().map(|lifted| lifted.is_kick) {
        Some(false) => tell(&state, Event::MemberRestored(target)).await,
        Some(true) => tell(&state, Event::MemberJoined(target)).await,
        None => {}
    }
    let people = lifted.map_or_else(Vec::new, |lifted| lifted.people);
    crate::discord::import::claim_waiting(&state, target, &people).await;
    Ok(StatusCode::NO_CONTENT)
}

/// Every removal in force. Requires BAN_MEMBERS, because this is the only
/// place a removed member is still nameable - the member list drops them.
///
/// The `invite_code` on each entry shows only as the member list shows it, through
/// [`super::super::invites::code_reader_scope`]: the code is redeemable for the role it grants.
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
    let readable = match super::super::invites::code_reader_scope(&state, ctx.user_id).await? {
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
