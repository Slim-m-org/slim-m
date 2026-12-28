// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The profile banner routes: an image, or a gif, drawn behind a profile card
//! instead of the profile colour. Same upload path, size and pixel limits as an
//! avatar; decision 0074.

use axum::extract::{Path, Query, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::response::Response;

use super::AppState;
use super::asset_response::{PictureAddress, serve_picture};
use super::error::ApiError;
use super::extract::{ASSET, Authed, AuthedLimited, Bytes, Json, UPLOAD, enforce};
use super::messages::parse_uuid;
use super::new_account::{self, Act};
use super::participant::Participant;
use super::user_avatars::{not_kept, unreadable};
use super::users::{AVATAR_MAX_BYTES, UserDto, to_dto};
use crate::ids::UserId;
use crate::media::{self, ImageProblem, Motion};
use crate::ratelimit::Class;

/// Uploads (or replaces) the caller's banner. The file is written before the row, as for an avatar.
pub(super) async fn upload_banner(
    Participant(ctx): Participant<UPLOAD>,
    State(state): State<AppState>,
    Bytes(body): Bytes,
) -> Result<Json<UserDto>, ApiError> {
    new_account::ask(&state, ctx.user_id, Act::Attach).await?;
    let target = ctx.user_id;
    let user_id = target.to_string();
    let picture = fitted_banner(&body).await?;
    let _guard = state.media.profile_guard().await;
    let written = state.media.write_user_banner(&user_id, picture).await;
    written.map_err(not_kept)?;
    let Some(user) = state.store.set_banner_updated(target).await? else {
        // The account went while this waited its turn, so the file just written has no owner.
        if let Err(err) = state.media.delete_user_banner(&user_id).await {
            tracing::warn!(error = %err, "failed to delete a deleted account's banner");
        }
        return Err(ApiError::Unauthorized);
    };
    super::joining::profile_changed(&state, target).await;
    Ok(Json(to_dto(&state.store, user).await?))
}

/// An uploaded banner as it is stored, or why it is refused.
pub(super) async fn fitted_banner(body: &[u8]) -> Result<Vec<u8>, ApiError> {
    if body.is_empty() {
        return Err(ApiError::BadRequest("banner is empty"));
    }
    if body.len() as u64 > AVATAR_MAX_BYTES {
        return Err(ApiError::BadRequest("banner is too large"));
    }
    media::check_image(body, Motion::AnimatedAllowed, media::MAX_PROFILE_IMAGE_SIDE).map_err(
        |problem| {
            ApiError::BadRequest(match problem {
                ImageProblem::Unsupported | ImageProblem::Animated => "unsupported banner type",
                ImageProblem::TooLarge => "banner must be at most 4096 pixels on a side",
            })
        },
    )?;

    Ok(media::fit_profile_image(body.to_vec(), media::BANNER_SIDE).await?)
}

/// Removes the caller's banner, so the profile colour shows again.
pub(super) async fn delete_banner(
    Authed(ctx): Authed,
    parts: Parts,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::ProfileEdit)?;
    let target = ctx.user_id;
    let _guard = state.media.profile_guard().await;
    let had_banner = state
        .store
        .user_profile(target)
        .await?
        .is_some_and(|user| user.banner_updated_at.is_some());
    state.store.clear_banner(target).await?;
    banner_was_cleared(&state, target, had_banner).await;
    Ok(StatusCode::NO_CONTENT)
}

/// Deletes the file behind a row that names it no more, and tells everybody.
pub(super) async fn banner_was_cleared(state: &AppState, target: UserId, had_banner: bool) {
    if let Err(err) = state.media.delete_user_banner(&target.to_string()).await {
        tracing::warn!(error = %err, "failed to delete a cleared banner file");
    }
    if had_banner {
        super::joining::profile_changed(state, target).await;
    }
}

/// Fetches a user's banner bytes; any authenticated caller may, like an avatar.
pub(super) async fn get_banner(
    AuthedLimited(ctx): AuthedLimited<ASSET>,
    Path(user_id): Path<String>,
    Query(asked): Query<PictureAddress>,
    State(state): State<AppState>,
) -> Result<Response, ApiError> {
    let user_id = UserId(parse_uuid(&user_id)?);
    super::joining::require_shown(&state, ctx.user_id, user_id).await?;
    banner_of(&state, user_id, &asked).await
}

/// The banner itself, for a caller some route already let in.
pub(crate) async fn banner_of(
    state: &AppState,
    user_id: UserId,
    asked: &PictureAddress,
) -> Result<Response, ApiError> {
    let user = state
        .store
        .user_profile(user_id)
        .await?
        .ok_or(ApiError::NotFound("user not found"))?;
    if user.banner_updated_at.is_none() {
        return Err(ApiError::NotFound("user has no banner"));
    }
    let bytes = state
        .media
        .read_user_banner(&user_id.to_string())
        .await
        .map_err(|err| unreadable(err, "user has no banner"))?;
    let content_type = media::sniff_content_type(&bytes).ok_or_else(|| {
        tracing::error!("stored banner bytes no longer match the upload allowlist");
        ApiError::Internal
    })?;
    let current = user.banner_updated_at;
    Ok(serve_picture(bytes, content_type, "banner", asked, current))
}
