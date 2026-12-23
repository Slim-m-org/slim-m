// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Claim codes: an administrator vouches that a member is somebody who was copied from
//! Discord, for people who cannot link their Discord account.

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::middleware::from_fn;
use axum::routing::post;
use serde::{Deserialize, Serialize};

use super::AppState;
use super::error::ApiError;
use super::extract::{AuthedLimited, Bytes, CLAIM_CODE, Json, PASSWORD, require_base_permission};
use super::messages::parse_uuid;
use super::post_commit::run_to_completion;
use super::recovery::ResetCodeIssued;
use super::role_ladder::Ladder;
use super::space_owner::turn_to_judge;
use crate::discord::import;
use crate::ids::UserId;
use crate::permissions::Permissions;
use crate::store::discord_import::{Claimable, NoClaim, NoCode};

const BODY_LIMIT: usize = 4 * 1024;
/// Longer than any code with dashes in it.
const MAX_CODE_CHARS: usize = 64;
const REFUSED: &str = "that code does not work, or not any more";

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/discord-import/people/{user_id}/claim-code", post(issue))
        .route("/me/discord-claim/preview", post(preview))
        .route(
            "/me/discord-claim",
            post(claim).layer(from_fn(run_to_completion)),
        )
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

impl From<NoCode> for ApiError {
    fn from(why: NoCode) -> Self {
        match why {
            NoCode::Unknown => Self::NotFound("nobody from Discord has that id"),
            NoCode::NotAPerson => Self::Conflict("a bot or webhook has nobody to claim it"),
            NoCode::Banned => Self::Conflict("that person is banned"),
            NoCode::Claimed => Self::Conflict("somebody has claimed that account already"),
            NoCode::BeingRemoved => Self::Conflict("what was copied is being removed"),
            NoCode::Internal(err) => err.into(),
        }
    }
}

impl From<NoClaim> for ApiError {
    fn from(why: NoClaim) -> Self {
        match why {
            NoClaim::Unusable => Self::NotFound(REFUSED),
            NoClaim::NotAPerson => Self::ForbiddenBecause("a bot cannot claim an account"),
            NoClaim::Trial => {
                Self::ForbiddenBecause("a trial account cannot claim one from Discord")
            }
            NoClaim::LinkedToAnother => {
                Self::Conflict("you have linked another Discord account than that person's")
            }
            NoClaim::SomebodyAlready => {
                Self::Conflict("you have claimed another account from Discord already")
            }
            NoClaim::Internal(err) => err.into(),
        }
    }
}

/// Like a reset code it hands an account over, so it needs the same proof and rank.
async fn issue(
    AuthedLimited(ctx): AuthedLimited<PASSWORD>,
    Path(user_id): Path<String>,
    State(state): State<AppState>,
    Bytes(body): Bytes,
) -> Result<Json<ResetCodeIssued>, ApiError> {
    let person = UserId(parse_uuid(&user_id)?);
    may_issue(&state, ctx.user_id, person).await?;
    super::reauth::require_admin_password(&state, ctx.user_id, &body).await?;
    let (judge, turn) = turn_to_judge(&state).await?;
    may_issue(&judge, ctx.user_id, person).await?;
    let issued = judge
        .store
        .issue_discord_claim_code(turn, ctx.user_id, person);
    let (code, expires_at) = issued.await?;
    Ok(Json(ResetCodeIssued { code, expires_at }))
}

async fn may_issue(state: &AppState, by: UserId, person: UserId) -> Result<(), ApiError> {
    require_base_permission(state, by, Permissions::ADMINISTRATOR).await?;
    check_rank(state, by, person).await
}

#[derive(Deserialize)]
struct CodeBody {
    code: String,
}

impl CodeBody {
    fn checked(&self) -> Result<&str, ApiError> {
        if self.code.chars().count() > MAX_CODE_CHARS {
            return Err(ApiError::NotFound(REFUSED));
        }
        Ok(&self.code)
    }
}

#[derive(Serialize)]
struct PreviewDto {
    user_id: String,
    display_name: String,
    messages: i64,
    avatar_updated_at: Option<i64>,
}

/// Whom a code is for. It is as good as whoever made it: roles that are above them by now are not
/// theirs to give any more.
async fn look_up(state: &AppState, member: UserId, code: &str) -> Result<Claimable, ApiError> {
    let person = state.store.look_up_discord_claim(member, code).await?;
    check_rank(state, person.issued_by, person.user_id)
        .await
        .map_err(|why| match why {
            ApiError::Internal => why,
            _ => ApiError::NotFound(REFUSED),
        })?;
    Ok(person)
}

/// Whether every role that `person` brings is below the highest of `by`.
async fn check_rank(state: &AppState, by: UserId, person: UserId) -> Result<(), ApiError> {
    if let Some(position) = state.store.highest_role_of_claim(person).await? {
        Ladder::of(state, by).await?.reach_role(position)?;
    }
    Ok(())
}

async fn preview(
    AuthedLimited(ctx): AuthedLimited<CLAIM_CODE>,
    State(state): State<AppState>,
    Json(body): Json<CodeBody>,
) -> Result<Json<PreviewDto>, ApiError> {
    let person = look_up(&state, ctx.user_id, body.checked()?).await?;
    Ok(Json(PreviewDto {
        user_id: person.user_id.to_string(),
        display_name: person.display_name,
        messages: person.messages,
        avatar_updated_at: person.avatar_updated_at,
    }))
}

#[derive(Serialize)]
struct ClaimDto {
    display_name: String,
    messages: i64,
    /// Roles that an administrator has to give, because they have power over others.
    held_back: Vec<String>,
}

async fn claim(
    AuthedLimited(ctx): AuthedLimited<CLAIM_CODE>,
    State(state): State<AppState>,
    Json(body): Json<CodeBody>,
) -> Result<Json<ClaimDto>, ApiError> {
    let code = body.checked()?;
    look_up(&state, ctx.user_id, code).await?;
    let (judge, turn) = turn_to_judge(&state).await?;
    look_up(&judge, ctx.user_id, code).await?;
    let done = judge.store.claim_with_code(turn, ctx.user_id, code);
    let (person, claim) = done.await?;
    Ok(Json(ClaimDto {
        display_name: person.display_name,
        messages: person.messages,
        held_back: import::announce_claim(&state, ctx.user_id, claim),
    }))
}
