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
use crate::discord::import;
use crate::ids::UserId;
use crate::permissions::Permissions;
use crate::store::discord_import::{NoClaim, NoCode};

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
    require_base_permission(&state, ctx.user_id, Permissions::ADMINISTRATOR).await?;
    super::reauth::require_admin_password(&state, ctx.user_id, &body).await?;
    let person = UserId(parse_uuid(&user_id)?);
    if let Some(position) = state.store.highest_role_of_claim(person).await? {
        Ladder::of(&state, ctx.user_id)
            .await?
            .reach_role(position)?;
    }
    let issued = state.store.issue_discord_claim_code(ctx.user_id, person);
    let (code, expires_at) = issued.await?;
    Ok(Json(ResetCodeIssued { code, expires_at }))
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

async fn preview(
    AuthedLimited(ctx): AuthedLimited<CLAIM_CODE>,
    State(state): State<AppState>,
    Json(body): Json<CodeBody>,
) -> Result<Json<PreviewDto>, ApiError> {
    let found = state
        .store
        .look_up_discord_claim(ctx.user_id, body.checked()?);
    let person = found.await?;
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
    let done = state.store.claim_with_code(ctx.user_id, body.checked()?);
    let (person, claim) = done.await?;
    Ok(Json(ClaimDto {
        display_name: person.display_name,
        messages: person.messages,
        held_back: import::announce_claim(&state, ctx.user_id, claim),
    }))
}
