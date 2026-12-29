// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The two pictures of a space: the small square icon beside its name, and the
//! banner on the invite landing card.
//!
//! Members and admins read them signed in; someone holding a usable invite code
//! reads them before they have an account. Nothing else reaches them.

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::response::Response;
use axum::routing::get;

use super::AppState;
use super::asset_response::serve_revalidated;
use super::error::ApiError;
use super::extract::{
    ASSET, Authed, AuthedLimited, Bytes, INVITE_CHECK, Json, RateLimited, UPLOAD, enforce,
    require_manage_server,
};
use super::manager_limited::ManagerLimited;
use super::still_picture::{Refusals, require_still_picture};
use super::user_avatars::unreadable;
use crate::hub::Event;
use crate::media;
use crate::ratelimit::Class;
use crate::store::{InviteCheck, now_ms};

/// The client crops to a square and downsizes first, so this is generous.
const ICON_MAX_BYTES: u64 = 512 * 1024;
/// Larger than an avatar: a banner is a wide picture.
const BANNER_MAX_BYTES: u64 = 4 * 1024 * 1024;

pub fn routes() -> Router<AppState> {
    let icon = Router::new()
        .route(
            "/space/icon",
            get(get_icon).post(upload_icon).delete(delete_icon),
        )
        .route("/invites/{code}/icon", get(get_invite_icon))
        .layer(DefaultBodyLimit::max(ICON_MAX_BYTES as usize));
    let banner = Router::new()
        .route(
            "/space/banner",
            get(get_banner).post(upload_banner).delete(delete_banner),
        )
        .route("/invites/{code}/banner", get(get_invite_banner))
        .layer(DefaultBodyLimit::max(BANNER_MAX_BYTES as usize));
    icon.merge(banner)
}

#[derive(Clone, Copy, Debug)]
pub(crate) enum SpacePicture {
    Icon,
    Banner,
}

/// What differs between the two besides where they are kept.
struct Rules {
    noun: &'static str,
    max_bytes: u64,
    max_side: u32,
    empty: &'static str,
    too_many_bytes: &'static str,
    missing: &'static str,
    refusals: Refusals,
}

const ICON: Rules = Rules {
    noun: "icon",
    max_bytes: ICON_MAX_BYTES,
    max_side: media::AVATAR_SIDE,
    empty: "icon is empty",
    too_many_bytes: "icon is too large",
    missing: "no icon",
    refusals: Refusals {
        unsupported: "unsupported icon type",
        animated: "icon must be a still image",
        too_large: "icon must be at most 4096 pixels on a side",
    },
};

const BANNER: Rules = Rules {
    noun: "banner",
    max_bytes: BANNER_MAX_BYTES,
    max_side: media::BANNER_SIDE,
    empty: "banner is empty",
    too_many_bytes: "banner is too large",
    missing: "no banner",
    refusals: Refusals {
        unsupported: "unsupported banner type",
        animated: "banner must be a still image",
        too_large: "banner must be at most 4096 pixels on a side",
    },
};

impl SpacePicture {
    const fn rules(self) -> &'static Rules {
        match self {
            Self::Icon => &ICON,
            Self::Banner => &BANNER,
        }
    }

    async fn updated_at(self, state: &AppState) -> anyhow::Result<Option<i64>> {
        let landing = state.store.space_landing().await?;
        Ok(match self {
            Self::Icon => landing.icon_updated_at,
            Self::Banner => landing.banner_updated_at,
        })
    }

    async fn set_updated_at(self, state: &AppState, at: Option<i64>) -> anyhow::Result<()> {
        match self {
            Self::Icon => state.store.set_space_icon(at).await,
            Self::Banner => state.store.set_space_banner(at).await,
        }
    }

    async fn write(self, state: &AppState, bytes: Vec<u8>) -> std::io::Result<()> {
        match self {
            Self::Icon => state.media.write_space_icon(bytes).await,
            Self::Banner => state.media.write_space_banner(bytes).await,
        }
    }

    async fn read(self, state: &AppState) -> std::io::Result<Vec<u8>> {
        match self {
            Self::Icon => state.media.read_space_icon().await,
            Self::Banner => state.media.read_space_banner().await,
        }
    }

    async fn delete(self, state: &AppState) -> std::io::Result<()> {
        match self {
            Self::Icon => state.media.delete_space_icon().await,
            Self::Banner => state.media.delete_space_banner().await,
        }
    }
}

// --- Handlers ---

#[derive(serde::Serialize)]
struct IconDto {
    icon_updated_at: i64,
}

#[derive(serde::Serialize)]
struct BannerDto {
    banner_updated_at: i64,
}

async fn upload_icon(
    ManagerLimited(_): ManagerLimited<UPLOAD>,
    State(state): State<AppState>,
    Bytes(body): Bytes,
) -> Result<Json<IconDto>, ApiError> {
    let icon_updated_at = store_picture(&state, SpacePicture::Icon, &body).await?;
    Ok(Json(IconDto { icon_updated_at }))
}

async fn upload_banner(
    ManagerLimited(_): ManagerLimited<UPLOAD>,
    State(state): State<AppState>,
    Bytes(body): Bytes,
) -> Result<Json<BannerDto>, ApiError> {
    let banner_updated_at = store_picture(&state, SpacePicture::Banner, &body).await?;
    Ok(Json(BannerDto { banner_updated_at }))
}

async fn delete_icon(
    Authed(ctx): Authed,
    parts: Parts,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    require_manage_server(&state, ctx.user_id).await?;
    clear_picture(&state, SpacePicture::Icon).await
}

async fn delete_banner(
    Authed(ctx): Authed,
    parts: Parts,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    require_manage_server(&state, ctx.user_id).await?;
    clear_picture(&state, SpacePicture::Banner).await
}

async fn get_icon(
    AuthedLimited(_ctx): AuthedLimited<ASSET>,
    State(state): State<AppState>,
) -> Result<Response, ApiError> {
    picture_response(&state, SpacePicture::Icon).await
}

async fn get_banner(
    AuthedLimited(_ctx): AuthedLimited<ASSET>,
    State(state): State<AppState>,
) -> Result<Response, ApiError> {
    picture_response(&state, SpacePicture::Banner).await
}

async fn get_invite_icon(
    _limited: RateLimited<INVITE_CHECK>,
    Path(code): Path<String>,
    State(state): State<AppState>,
) -> Result<Response, ApiError> {
    invite_response(&state, SpacePicture::Icon, &code).await
}

async fn get_invite_banner(
    _limited: RateLimited<INVITE_CHECK>,
    Path(code): Path<String>,
    State(state): State<AppState>,
) -> Result<Response, ApiError> {
    invite_response(&state, SpacePicture::Banner, &code).await
}

// --- What both do ---

/// Checks and keeps an uploaded picture, answering when it was set.
async fn store_picture(
    state: &AppState,
    picture: SpacePicture,
    body: &[u8],
) -> Result<i64, ApiError> {
    let rules = picture.rules();
    if body.is_empty() {
        return Err(ApiError::BadRequest(rules.empty));
    }
    if body.len() as u64 > rules.max_bytes {
        return Err(ApiError::BadRequest(rules.too_many_bytes));
    }
    require_still_picture(body, &rules.refusals)?;
    let fitted = media::fit_profile_image(body.to_vec(), rules.max_side).await?;
    let _guard = state.media.profile_guard().await;
    picture.write(state, fitted).await.map_err(|err| {
        tracing::error!(error = %err, picture = rules.noun, "failed to write a space picture");
        ApiError::Internal
    })?;
    let at = now_ms();
    picture.set_updated_at(state, Some(at)).await?;
    state.hub.publish(Event::SpaceSettingsChanged);
    Ok(at)
}

async fn clear_picture(state: &AppState, picture: SpacePicture) -> Result<StatusCode, ApiError> {
    let _guard = state.media.profile_guard().await;
    picture.set_updated_at(state, None).await?;
    state.hub.publish(Event::SpaceSettingsChanged);
    if let Err(err) = picture.delete(state).await {
        let noun = picture.rules().noun;
        tracing::warn!(error = %err, picture = noun, "failed to delete a cleared space picture's file");
    }
    Ok(StatusCode::NO_CONTENT)
}

/// Served only for a usable code, so a picture is no more public than the
/// invite check that already discloses the deployment's name.
async fn invite_response(
    state: &AppState,
    picture: SpacePicture,
    code: &str,
) -> Result<Response, ApiError> {
    match state
        .store
        .check_invite(&super::invites::invite_code_key(code))
        .await?
    {
        InviteCheck::Usable(_) => picture_response(state, picture).await,
        InviteCheck::Unusable => Err(ApiError::NotFound(picture.rules().missing)),
    }
}

pub(crate) async fn picture_response(
    state: &AppState,
    picture: SpacePicture,
) -> Result<Response, ApiError> {
    let rules = picture.rules();
    if picture.updated_at(state).await?.is_none() {
        return Err(ApiError::NotFound(rules.missing));
    }
    let bytes = picture.read(state).await;
    let bytes = bytes.map_err(|err| unreadable(err, rules.missing))?;
    let content_type = media::sniff_content_type(&bytes).ok_or_else(|| {
        tracing::error!(
            picture = rules.noun,
            "stored space picture bytes no longer match the upload allowlist"
        );
        ApiError::Internal
    })?;
    Ok(serve_revalidated(bytes, content_type, rules.noun))
}
