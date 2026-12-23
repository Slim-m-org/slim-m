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
use super::participant::Participant;
use super::users::{AVATAR_MAX_BYTES, UserDto, to_dto};
use crate::hub::Event;
use crate::ids::UserId;
use crate::media::{self, ImageProblem, Motion};
use crate::ratelimit::Class;

/// Uploads (or replaces) the caller's banner. The file is written before the row, as for an avatar.
pub(super) async fn upload_banner(
    Participant(ctx): Participant<UPLOAD>,
    State(state): State<AppState>,
    Bytes(body): Bytes,
) -> Result<Json<UserDto>, ApiError> {
    store_banner(&state, ctx.user_id, &body, ApiError::Unauthorized).await
}

/// The checks and the write behind every banner upload; `gone` answers for an account deleted meanwhile.
pub(super) async fn store_banner(
    state: &AppState,
    target: UserId,
    body: &[u8],
    gone: ApiError,
) -> Result<Json<UserDto>, ApiError> {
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

    let user_id = target.to_string();
    let body = media::fit_profile_image(body.to_vec(), media::BANNER_SIDE).await?;
    let _guard = state.media.profile_guard().await;
    state
        .media
        .write_user_banner(&user_id, body)
        .await
        .map_err(|err| {
            tracing::error!(error = %err, "failed to write an uploaded banner");
            ApiError::Internal
        })?;
    let Some(user) = state.store.set_banner_updated(target).await? else {
        // The account went while this waited its turn, so the file just written has no owner.
        if let Err(err) = state.media.delete_user_banner(&user_id).await {
            tracing::warn!(error = %err, "failed to delete a deleted account's banner");
        }
        return Err(gone);
    };
    state.hub.publish(Event::ProfileChanged(target));
    Ok(Json(to_dto(&state.store, user).await?))
}

/// Removes the caller's banner, so the profile colour shows again.
pub(super) async fn delete_banner(
    Authed(ctx): Authed,
    parts: Parts,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::ProfileEdit)?;
    remove_banner(&state, ctx.user_id).await
}

/// The removal behind every banner delete, whoever it is for.
pub(super) async fn remove_banner(
    state: &AppState,
    target: UserId,
) -> Result<StatusCode, ApiError> {
    let _guard = state.media.profile_guard().await;
    let had_banner = state
        .store
        .user_profile(target)
        .await?
        .is_some_and(|user| user.banner_updated_at.is_some());
    state.store.clear_banner(target).await?;
    if let Err(err) = state.media.delete_user_banner(&target.to_string()).await {
        tracing::warn!(error = %err, "failed to delete a cleared banner file");
    }
    if had_banner {
        state.hub.publish(Event::ProfileChanged(target));
    }
    Ok(StatusCode::NO_CONTENT)
}

/// Fetches a user's banner bytes; any authenticated caller may, like an avatar.
pub(super) async fn get_banner(
    AuthedLimited(_ctx): AuthedLimited<ASSET>,
    Path(user_id): Path<String>,
    Query(asked): Query<PictureAddress>,
    State(state): State<AppState>,
) -> Result<Response, ApiError> {
    banner_of(&state, UserId(parse_uuid(&user_id)?), &asked).await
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
        .map_err(|err| {
            tracing::error!(error = %err, "failed to read a stored banner");
            ApiError::Internal
        })?;
    let content_type = media::sniff_content_type(&bytes).ok_or_else(|| {
        tracing::error!("stored banner bytes no longer match the upload allowlist");
        ApiError::Internal
    })?;
    let current = user.banner_updated_at;
    Ok(serve_picture(bytes, content_type, "banner", asked, current))
}
