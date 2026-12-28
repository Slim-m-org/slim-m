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
use super::new_account::{self, Act};
use super::participant::Participant;
use super::users::{AVATAR_MAX_BYTES, UserDto, to_dto};
use crate::ids::UserId;
use crate::media::{self, WaitingPicture};
use crate::ratelimit::Class;
use crate::store::Turn;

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
    let target = ctx.user_id;
    new_account::ask(&state, target, Act::Attach).await?;
    let picture = fitted_avatar(&body).await?;
    let _guard = state.media.profile_guard().await;
    let written = state.media.write_avatar(&target.to_string(), picture).await;
    written.map_err(not_kept)?;

    let Some(user) = state.store.set_avatar_updated(target).await? else {
        // The account went while this waited its turn, so the file just written has no owner.
        if let Err(err) = state.media.delete_avatar(&target.to_string()).await {
            tracing::warn!(error = %err, "failed to delete a deleted account's avatar");
        }
        return Err(ApiError::Unauthorized);
    };
    // Announced like a rename: a client's avatar cache is keyed by `avatar_updated_at`, so with no event every other client draws the old picture until it restarts.
    super::joining::profile_changed(&state, target).await;
    Ok(Json(to_dto(&state.store, user).await?))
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

/// The answer to an upload whose file the disk did not take.
pub(super) fn not_kept(err: std::io::Error) -> ApiError {
    tracing::error!(error = %err, "failed to write an uploaded picture");
    ApiError::Internal
}

/// Puts a new picture in place and makes the change in `turn` count, in this order: once the
/// version is new, nobody is shown the old picture for it, which they would keep.
pub(super) async fn show(
    state: &AppState,
    turn: Turn,
    picture: WaitingPicture,
) -> Result<(), ApiError> {
    let placed = state.media.place_picture(picture).await.map_err(not_kept)?;
    turn.commit().await?;
    if let Err(err) = state.media.record_picture(placed).await {
        tracing::warn!(error = %err, "a new picture is not recorded for the backup yet; the next sweep does it");
    }
    Ok(())
}

/// Why a picture its row promises cannot be shown. One without a file is as good as none.
pub(super) fn unreadable(err: std::io::Error, none: &'static str) -> ApiError {
    if err.kind() == std::io::ErrorKind::NotFound {
        tracing::warn!("a profile picture has no file: {none}");
        return ApiError::NotFound(none);
    }
    tracing::error!(error = %err, "failed to read a stored profile picture");
    ApiError::Internal
}

/// Removes the caller's avatar.
pub(super) async fn delete_avatar(
    Authed(ctx): Authed,
    parts: Parts,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::ProfileEdit)?;
    let target = ctx.user_id;
    let _guard = state.media.profile_guard().await;
    let had_avatar = state
        .store
        .user_profile(target)
        .await?
        .is_some_and(|user| user.avatar_updated_at.is_some());
    state.store.clear_avatar(target).await?;
    avatar_was_cleared(&state, target, had_avatar).await;
    Ok(StatusCode::NO_CONTENT)
}

/// Deletes the file behind a row that names it no more, and tells everybody.
pub(super) async fn avatar_was_cleared(state: &AppState, target: UserId, had_avatar: bool) {
    if let Err(err) = state.media.delete_avatar(&target.to_string()).await {
        tracing::warn!(error = %err, "failed to delete a cleared avatar file");
    }
    // Only when a picture was there: clearing nothing changes nothing for anyone to refetch.
    if had_avatar {
        super::joining::profile_changed(state, target).await;
    }
}

/// Fetches a user's avatar bytes. Any authenticated caller may fetch any
/// live user's avatar: it is a public profile picture, gated the same way
/// the rest of a `UserProfile` is (authentication only, no channel
/// permission), not a message attachment.
pub(super) async fn get_avatar(
    AuthedLimited(ctx): AuthedLimited<ASSET>,
    Path(user_id): Path<String>,
    Query(asked): Query<PictureAddress>,
    State(state): State<AppState>,
) -> Result<Response, ApiError> {
    let user_id = UserId(parse_uuid(&user_id)?);
    super::joining::require_shown(&state, ctx.user_id, user_id).await?;
    avatar_of(&state, user_id, &asked).await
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
        .map_err(|err| unreadable(err, "user has no avatar"))?;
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
