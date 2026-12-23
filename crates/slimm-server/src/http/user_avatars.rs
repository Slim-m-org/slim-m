// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The avatar routes, split out of `users.rs` when that file reached its
//! 500-line ceiling.
//!
//! They sit apart cleanly because they are the only handlers here that touch
//! bytes on disk rather than rows: each one pairs a `media` write or delete
//! with the profile row that points at it, and the ordering between those two
//! is the whole subtlety of this file.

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
use crate::media;
use crate::ratelimit::Class;
use crate::store::User;

/// Uploads (or replaces) the caller's avatar. Deliberately not an attachment:
/// one mutable image per user, keyed by user id rather than content hash, and
/// replaced wholesale rather than accumulated - see migration 0013.
///
/// The file and row change under [`media::Media::profile_guard`], so a delete from another device
/// cannot land between them. The file is written before the database row is updated, so a crash
/// between the two steps leaves the old row pointing at bytes that were just
/// overwritten (self-heals on the next successful upload) rather than a row
/// that promises an avatar no file backs.
///
/// An avatar is always a still picture of bounded size: a PDF is a valid
/// attachment and not a valid avatar, and neither is an animated GIF. The
/// content type itself is not stored here; [`get_avatar`] re-sniffs it from disk.
pub(super) async fn upload_avatar(
    Participant(ctx): Participant<UPLOAD>,
    State(state): State<AppState>,
    Bytes(body): Bytes,
) -> Result<Json<UserDto>, ApiError> {
    store_avatar(&state, ctx.user_id, &body, ApiError::Unauthorized).await
}

/// [`keep_avatar`] with the profile as the answer; `gone` answers for an account deleted meanwhile.
pub(super) async fn store_avatar(
    state: &AppState,
    target: UserId,
    body: &[u8],
    gone: ApiError,
) -> Result<Json<UserDto>, ApiError> {
    let user = keep_avatar(state, target, body).await?.ok_or(gone)?;
    Ok(Json(to_dto(&state.store, user).await?))
}

/// The checks and the write behind every avatar upload, a webhook's too. `None` when the account
/// is gone.
pub(super) async fn keep_avatar(
    state: &AppState,
    target: UserId,
    body: &[u8],
) -> Result<Option<User>, ApiError> {
    let picture = fitted_avatar(body).await?;
    let _guard = state.media.profile_guard().await;
    write_avatar(state, target, picture).await?;

    let Some(user) = state.store.set_avatar_updated(target).await? else {
        // The account went while this waited its turn, so the file just written has no owner.
        if let Err(err) = state.media.delete_avatar(&target.to_string()).await {
            tracing::warn!(error = %err, "failed to delete a deleted account's avatar");
        }
        return Ok(None);
    };
    // Announced like a rename: a client's avatar cache is keyed by `avatar_updated_at`, so with no event every other client draws the old picture until it restarts.
    state.hub.publish(Event::ProfileChanged(target));
    Ok(Some(user))
}

/// An uploaded avatar as it is stored, or why it is refused.
pub(super) async fn fitted_avatar(body: &[u8]) -> Result<Vec<u8>, ApiError> {
    if body.is_empty() {
        return Err(ApiError::BadRequest("avatar is empty"));
    }
    if body.len() as u64 > AVATAR_MAX_BYTES {
        return Err(ApiError::BadRequest("avatar is too large"));
    }
    super::still_picture::require_still_picture(
        body,
        &super::still_picture::Refusals {
            unsupported: "unsupported avatar type",
            animated: "avatar must be a still image",
            too_large: "avatar must be at most 4096 pixels on a side",
        },
    )?;

    Ok(media::fit_profile_image(body.to_vec(), media::AVATAR_SIDE).await?)
}

/// Puts the file in place, which only counts once the row says so. The caller holds the guard.
pub(super) async fn write_avatar(
    state: &AppState,
    target: UserId,
    picture: Vec<u8>,
) -> Result<(), ApiError> {
    let written = state.media.write_avatar(&target.to_string(), picture).await;
    written.map_err(|err| {
        tracing::error!(error = %err, "failed to write an uploaded avatar");
        ApiError::Internal
    })
}

/// Removes the caller's avatar.
pub(super) async fn delete_avatar(
    Authed(ctx): Authed,
    parts: Parts,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::ProfileEdit)?;
    remove_avatar(&state, ctx.user_id).await
}

/// The removal behind every avatar delete, whoever it is for.
pub(super) async fn remove_avatar(
    state: &AppState,
    target: UserId,
) -> Result<StatusCode, ApiError> {
    let _guard = state.media.profile_guard().await;
    let had_avatar = state
        .store
        .user_profile(target)
        .await?
        .is_some_and(|user| user.avatar_updated_at.is_some());
    state.store.clear_avatar(target).await?;
    avatar_was_cleared(state, target, had_avatar).await;
    Ok(StatusCode::NO_CONTENT)
}

/// Deletes the file behind a row that names it no more, and tells everybody.
pub(super) async fn avatar_was_cleared(state: &AppState, target: UserId, had_avatar: bool) {
    if let Err(err) = state.media.delete_avatar(&target.to_string()).await {
        tracing::warn!(error = %err, "failed to delete a cleared avatar file");
    }
    // Only when a picture was there: clearing nothing changes nothing for anyone to refetch.
    if had_avatar {
        state.hub.publish(Event::ProfileChanged(target));
    }
}

/// Fetches a user's avatar bytes. Any authenticated caller may fetch any
/// live user's avatar: it is a public profile picture, gated the same way
/// the rest of a `UserProfile` is (authentication only, no channel
/// permission), not a message attachment.
pub(super) async fn get_avatar(
    AuthedLimited(_ctx): AuthedLimited<ASSET>,
    Path(user_id): Path<String>,
    Query(asked): Query<PictureAddress>,
    State(state): State<AppState>,
) -> Result<Response, ApiError> {
    avatar_of(&state, UserId(parse_uuid(&user_id)?), &asked).await
}

/// The avatar itself, for a caller some route already let in.
pub(crate) async fn avatar_of(
    state: &AppState,
    user_id: UserId,
    asked: &PictureAddress,
) -> Result<Response, ApiError> {
    let user = state
        .store
        .user_profile(user_id)
        .await?
        .ok_or(ApiError::NotFound("user not found"))?;
    if user.avatar_updated_at.is_none() {
        return Err(ApiError::NotFound("user has no avatar"));
    }

    let bytes = state
        .media
        .read_avatar(&user_id.to_string())
        .await
        .map_err(|err| {
            tracing::error!(error = %err, "failed to read a stored avatar");
            ApiError::Internal
        })?;
    // Re-sniffed from disk: the bytes cannot disagree with themselves.
    let content_type = media::sniff_content_type(&bytes).ok_or_else(|| {
        tracing::error!("stored avatar bytes no longer match the upload allowlist");
        ApiError::Internal
    })?;
    let current = user.avatar_updated_at;
    Ok(serve_picture(bytes, content_type, "avatar", asked, current))
}

impl From<media::FitError> for ApiError {
    fn from(err: media::FitError) -> Self {
        match err {
            media::FitError::Busy => ApiError::Unavailable,
            media::FitError::Failed(e) => e.into(),
        }
    }
}
