// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The routes of a profile's two wide pictures: the banner, drawn behind the
//! profile card instead of the profile colour, and the picture of its own a
//! call tile may stand on. An image or a gif each, with an avatar's upload
//! path, size and pixel limits; decision 0074.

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
use crate::media::{self, ImageProblem, Media, Motion, WaitingPicture};
use crate::ratelimit::Class;
use crate::store::{CallTile, SessionContext, Store, Turn, User};

/// The two share every limit and every step.
#[derive(Debug, Clone, Copy)]
pub(super) enum WidePicture {
    Banner,
    CallTile,
}

/// What a picture that cannot be taken is told.
struct Refusals {
    empty: &'static str,
    too_many_bytes: &'static str,
    unsupported: &'static str,
    too_large: &'static str,
}

impl WidePicture {
    fn refusals(self) -> Refusals {
        match self {
            Self::Banner => Refusals {
                empty: "banner is empty",
                too_many_bytes: "banner is too large",
                unsupported: "unsupported banner type",
                too_large: "banner must be at most 4096 pixels on a side",
            },
            Self::CallTile => Refusals {
                empty: "picture is empty",
                too_many_bytes: "picture is too large",
                unsupported: "unsupported picture type",
                too_large: "picture must be at most 4096 pixels on a side",
            },
        }
    }

    fn none(self) -> &'static str {
        match self {
            Self::Banner => "user has no banner",
            Self::CallTile => "user has no call tile picture",
        }
    }

    fn file_name(self) -> &'static str {
        match self {
            Self::Banner => "banner",
            Self::CallTile => "call-tile",
        }
    }

    /// When `user`'s was set, `None` for none.
    pub(super) fn version_of(self, user: &User) -> Option<i64> {
        match self {
            Self::Banner => user.banner_updated_at,
            Self::CallTile => user.call_tile_picture_updated_at,
        }
    }

    /// An uploaded picture as it is stored, or why it is refused.
    pub(super) async fn fitted(self, body: &[u8]) -> Result<Vec<u8>, ApiError> {
        let refusals = self.refusals();
        if body.is_empty() {
            return Err(ApiError::BadRequest(refusals.empty));
        }
        if body.len() as u64 > AVATAR_MAX_BYTES {
            return Err(ApiError::BadRequest(refusals.too_many_bytes));
        }
        media::check_image(body, Motion::AnimatedAllowed, media::MAX_PROFILE_IMAGE_SIDE).map_err(
            |problem| {
                ApiError::BadRequest(match problem {
                    ImageProblem::Unsupported | ImageProblem::Animated => refusals.unsupported,
                    ImageProblem::TooLarge => refusals.too_large,
                })
            },
        )?;
        Ok(media::fit_profile_image(body.to_vec(), media::BANNER_SIDE).await?)
    }

    pub(super) async fn hold(
        self,
        media: &Media,
        user_id: &str,
        picture: Vec<u8>,
    ) -> std::io::Result<WaitingPicture> {
        match self {
            Self::Banner => media.hold_user_banner(user_id, picture).await,
            Self::CallTile => media.hold_call_tile_picture(user_id, picture).await,
        }
    }

    async fn write(self, media: &Media, user_id: &str, picture: Vec<u8>) -> std::io::Result<()> {
        match self {
            Self::Banner => media.write_user_banner(user_id, picture).await,
            Self::CallTile => media.write_call_tile_picture(user_id, picture).await,
        }
    }

    async fn read(self, media: &Media, user_id: &str) -> std::io::Result<Vec<u8>> {
        match self {
            Self::Banner => media.read_user_banner(user_id).await,
            Self::CallTile => media.read_call_tile_picture(user_id).await,
        }
    }

    async fn delete(self, media: &Media, user_id: &str) -> std::io::Result<()> {
        match self {
            Self::Banner => media.delete_user_banner(user_id).await,
            Self::CallTile => media.delete_call_tile_picture(user_id).await,
        }
    }

    async fn set_updated(self, store: &Store, user_id: UserId) -> anyhow::Result<Option<User>> {
        match self {
            Self::Banner => store.set_banner_updated(user_id).await,
            Self::CallTile => store.set_call_tile_picture_updated(user_id).await,
        }
    }

    pub(super) async fn stamp(
        self,
        store: &Store,
        turn: &mut Turn,
        user_id: UserId,
    ) -> anyhow::Result<bool> {
        match self {
            Self::Banner => store.stamp_banner(turn, user_id).await,
            Self::CallTile => store.stamp_call_tile_picture(turn, user_id).await,
        }
    }

    pub(super) async fn clear_in(
        self,
        store: &Store,
        turn: Turn,
        user_id: UserId,
    ) -> anyhow::Result<()> {
        match self {
            Self::Banner => store.clear_banner_in(turn, user_id).await?,
            Self::CallTile => store.clear_call_tile_picture_in(turn, user_id).await?,
        };
        Ok(())
    }

    /// Deletes the file behind a row that names it no more, and tells everybody.
    pub(super) async fn was_cleared(self, state: &AppState, target: UserId, had_one: bool) {
        if let Err(err) = self.delete(&state.media, &target.to_string()).await {
            tracing::warn!(error = %err, picture = ?self, "failed to delete a cleared picture file");
        }
        if had_one {
            super::joining::profile_changed(state, target).await;
        }
    }
}

/// Uploads (or replaces) the caller's own. The file is written before the row, as for an avatar.
async fn upload(
    state: &AppState,
    ctx: &SessionContext,
    which: WidePicture,
    body: &[u8],
) -> Result<Json<UserDto>, ApiError> {
    let target = ctx.user_id;
    let user_id = target.to_string();
    let picture = which.fitted(body).await?;
    let _guard = state.media.profile_guard().await;
    let written = which.write(&state.media, &user_id, picture).await;
    written.map_err(not_kept)?;
    let Some(user) = which.set_updated(&state.store, target).await? else {
        // The account went while this waited its turn, so the file just written has no owner.
        if let Err(err) = which.delete(&state.media, &user_id).await {
            tracing::warn!(error = %err, picture = ?which, "failed to delete a deleted account's picture");
        }
        return Err(ApiError::Unauthorized);
    };
    super::joining::profile_changed(state, target).await;
    Ok(Json(to_dto(&state.store, user).await?))
}

async fn delete(
    state: &AppState,
    ctx: &SessionContext,
    which: WidePicture,
) -> Result<StatusCode, ApiError> {
    let target = ctx.user_id;
    let _guard = state.media.profile_guard().await;
    let before = state.store.user_profile(target).await?;
    let had_one = before.is_some_and(|user| which.version_of(&user).is_some());
    let turn = state.store.turn().await?;
    which.clear_in(&state.store, turn, target).await?;
    which.was_cleared(state, target, had_one).await;
    Ok(StatusCode::NO_CONTENT)
}

pub(super) async fn upload_banner(
    Participant(ctx): Participant<UPLOAD>,
    State(state): State<AppState>,
    Bytes(body): Bytes,
) -> Result<Json<UserDto>, ApiError> {
    new_account::ask(&state, ctx.user_id, Act::Attach).await?;
    upload(&state, &ctx, WidePicture::Banner, &body).await
}

/// The tile stands on the picture from then on.
pub(super) async fn upload_call_tile_picture(
    Participant(ctx): Participant<UPLOAD>,
    State(state): State<AppState>,
    Bytes(body): Bytes,
) -> Result<Json<UserDto>, ApiError> {
    new_account::ask(&state, ctx.user_id, Act::Attach).await?;
    upload(&state, &ctx, WidePicture::CallTile, &body).await
}

/// Removes the caller's banner, so the profile colour shows again.
pub(super) async fn delete_banner(
    Authed(ctx): Authed,
    parts: Parts,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::ProfileEdit)?;
    delete(&state, &ctx, WidePicture::Banner).await
}

/// Removes the call tile's own picture; a tile that stood on it is the banner again.
pub(super) async fn delete_call_tile_picture(
    Authed(ctx): Authed,
    parts: Parts,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::ProfileEdit)?;
    delete(&state, &ctx, WidePicture::CallTile).await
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

/// Fetches a user's call tile picture. Kept under another choice it is its owner's alone, so
/// unlike a banner, which stays on the card, others are told there is none.
pub(super) async fn get_call_tile_picture(
    AuthedLimited(ctx): AuthedLimited<ASSET>,
    Path(user_id): Path<String>,
    Query(asked): Query<PictureAddress>,
    State(state): State<AppState>,
) -> Result<Response, ApiError> {
    let user_id = UserId(parse_uuid(&user_id)?);
    super::joining::require_shown(&state, ctx.user_id, user_id).await?;
    let which = WidePicture::CallTile;
    if user_id != ctx.user_id {
        let user = state.store.user_profile(user_id).await?;
        if user.is_some_and(|user| user.look.call_tile != Some(CallTile::Picture)) {
            return Err(ApiError::NotFound(which.none()));
        }
    }
    picture_of(&state, user_id, which, &asked).await
}

/// The banner itself, for a caller some route already let in.
pub(crate) async fn banner_of(
    state: &AppState,
    user_id: UserId,
    asked: &PictureAddress,
) -> Result<Response, ApiError> {
    picture_of(state, user_id, WidePicture::Banner, asked).await
}

async fn picture_of(
    state: &AppState,
    user_id: UserId,
    which: WidePicture,
    asked: &PictureAddress,
) -> Result<Response, ApiError> {
    let user = state
        .store
        .user_profile(user_id)
        .await?
        .ok_or(ApiError::NotFound("user not found"))?;
    let Some(current) = which.version_of(&user) else {
        return Err(ApiError::NotFound(which.none()));
    };
    let bytes = which
        .read(&state.media, &user_id.to_string())
        .await
        .map_err(|err| unreadable(err, which.none()))?;
    let content_type = media::sniff_content_type(&bytes).ok_or_else(|| {
        tracing::error!(picture = ?which, "stored picture bytes no longer match the upload allowlist");
        ApiError::Internal
    })?;
    let name = which.file_name();
    Ok(serve_picture(
        bytes,
        content_type,
        name,
        asked,
        Some(current),
    ))
}
