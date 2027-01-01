// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! User profile routes: the caller's own account (`/me`), public profiles
//! (`/users`); the member list lives in `members_list`.
//!
//! Every profile returned here is the narrow public shape only: id,
//! username, display name, and creation time. Nothing from the auth tables
//! is reachable through any of these routes, and a deleted or anonymized
//! account answers exactly like an id that was never used, so none of them
//! can be used to confirm someone deleted their account.

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::routing::{get, post};
use serde::{Deserialize, Serialize};

use super::AppState;
use super::auth::validate_label;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json, PROFILE_EDIT, Query};
use super::messages::parse_uuid;
use super::new_account::{self, Act};
use super::participant::require_not_timed_out;
use super::user_avatars::{delete_avatar, get_avatar, upload_avatar};
use super::user_look::{LookDto, LookRequest};
use super::user_status::{
    validate_about, validate_profile_color, validate_profile_color_rgb, validate_pronouns,
    validate_status_text,
};
use super::wide_pictures::{
    delete_banner, delete_call_tile_picture, get_banner, get_call_tile_picture, upload_banner,
    upload_call_tile_picture,
};
use crate::ids::UserId;
use crate::store::{CallTile, ProfileLook};
use public_profile::default_profile_color;
pub(super) use public_profile::{UserDto, to_dto, to_dtos};

mod public_profile;

const BODY_LIMIT: usize = 4 * 1024;

/// Largest avatar a user may upload. Tighter than the general attachment
/// ceiling and not operator-configurable: an avatar is always a small,
/// single image, never a document or a large photo, so there is nothing here
/// a self-host operator would need to tune.
pub(super) const AVATAR_MAX_BYTES: u64 = 2 * 1024 * 1024;

/// Most ids `GET /users` may be asked about in one request.
const MAX_USER_BATCH: usize = 100;

/// The user profile routes, mounted by [`super::router`].
///
/// Two sub-routers rather than one: `/me/avatar` needs a body-size ceiling
/// large enough for an image, while every other route here (all plain JSON
/// or bodyless) is deliberately kept to [`BODY_LIMIT`]. Merging them after
/// building each with its own `.layer(...)` keeps the small ceiling for the
/// routes that never needed a bigger one.
pub fn routes() -> Router<AppState> {
    let profile = Router::new()
        .route("/me", get(get_me).patch(update_me))
        .route("/users", get(list_users))
        .route("/users/{user_id}", get(get_user))
        .route("/members/{user_id}", get(get_user))
        .route("/users/{user_id}/avatar", get(get_avatar))
        .route("/users/{user_id}/banner", get(get_banner))
        .route(
            "/users/{user_id}/call-tile-picture",
            get(get_call_tile_picture),
        )
        .layer(DefaultBodyLimit::max(BODY_LIMIT));

    let avatar_upload = Router::new()
        .route("/me/avatar", post(upload_avatar).delete(delete_avatar))
        .route("/me/banner", post(upload_banner).delete(delete_banner))
        .route(
            "/me/call-tile-picture",
            post(upload_call_tile_picture).delete(delete_call_tile_picture),
        )
        .layer(DefaultBodyLimit::max(AVATAR_MAX_BYTES as usize));

    profile.merge(avatar_upload)
}

// --- Wire types ---

#[derive(Serialize)]
struct MeDto {
    id: String,
    username: String,
    display_name: String,
    created_at: i64,
    avatar_updated_at: Option<i64>,
    banner_updated_at: Option<i64>,
    /// Its presence, null or not, is how an app knows that this server keeps such a picture.
    call_tile_picture_updated_at: Option<i64>,
    /// The caller's base, deployment-level permission bitmask: the
    /// `@everyone` role plus every role they hold, ignoring any per-channel
    /// overwrite. A client uses this to decide which actions to show, but
    /// that is a UI nicety only; every write is re-authorized server-side
    /// from scratch regardless of what a client chose to display.
    ///
    /// Already has any timeout subtracted, so a client that greys the
    /// composer on a missing SEND_MESSAGES bit needs no separate rule for
    /// being timed out; [`Self::timed_out_until`] is what says *why*.
    permissions: i64,
    /// The caller's role names, ids and colours, exactly as [`UserDto`] has them.
    roles: Vec<String>,
    role_ids: Vec<String>,
    role_colors: Vec<Option<i64>>,
    role_colors_rgb: Vec<Option<i64>>,
    /// When the caller's own timeout lifts, or `null`. Present so the client
    /// can name what happened rather than leaving somebody with a disabled
    /// composer and no explanation.
    timed_out_until: Option<i64>,
    /// Why the caller was timed out, or `null` if they are not timed out, or
    /// the moderator left no reason. Self-view only: this is moderation
    /// information about the caller, so it belongs on [`MeDto`] and must
    /// never appear on [`UserDto`], which other members can read.
    timeout_reason: Option<String>,
    /// The caller's own status line, or `null`; see [`UserDto::status_text`].
    status_text: Option<String>,
    /// The caller's own pronouns, or `null`; see [`UserDto::pronouns`].
    pronouns: Option<String>,
    /// The caller's own about line, or `null`; see [`UserDto::about`].
    about: Option<String>,
    /// The caller's own profile colour index, or `null`; see
    /// [`UserDto::profile_color`].
    profile_color: i64,
    /// The caller's own custom colour, or `null`; see [`UserDto::profile_color_rgb`].
    profile_color_rgb: Option<i64>,
    #[serde(flatten)]
    look: LookDto,
    /// The caller's own stored presence choice (`online`, `away`, `dnd` or
    /// `hidden`). Self-view only: a hidden choice is invisible to everyone
    /// else, so this must never appear on [`UserDto`] or any other-user shape.
    presence_visibility: String,
    /// A bot's assigned command prefix; absent for a person and for a bot with none.
    #[serde(skip_serializing_if = "Option::is_none")]
    bot_prefix: Option<String>,
    /// Whether the caller is the Space owner, who stands above every role.
    is_owner: bool,
    /// The highest position among the caller's roles, `None` for none: where the role ladder
    /// stands them.
    top_role_position: Option<i64>,
    /// Whether the caller is a passwordless trial account; left out for everyone else.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    trial: bool,
    /// Seconds this account is still held to the new account limits, or null when it is not.
    new_account_seconds_left: Option<i64>,
}

/// The editable half of a profile.
///
/// Username is deliberately not a field: it backs the live per-account
/// uniqueness index (`users_username_live`), and changing it needs a dedicated
/// flow that can handle the resulting collision. That is why it is absent
/// rather than accepted and quietly ignored.
///
/// Every field is optional, absence meaning "leave it as it is" - the same
/// "at least one, absent means untouched" convention
/// `channels::UpdateChannelRequest` uses for its own name and topic, so a
/// caller changing only one field never has to resend the rest to satisfy
/// fields this route no longer requires. At least one must be present.
#[derive(Deserialize)]
struct UpdateMeRequest {
    #[serde(default)]
    display_name: Option<String>,
    /// Present (even as an empty or whitespace-only string) replaces it,
    /// clearing it back to `None` if the trimmed value is blank - see
    /// [`validate_status_text`].
    #[serde(default)]
    status_text: Option<String>,
    /// Same "present, even blank, replaces it" shape as `status_text`; see
    /// [`validate_pronouns`].
    #[serde(default)]
    pronouns: Option<String>,
    /// Same "present, even blank, replaces it" shape as `status_text`; see
    /// [`validate_about`].
    #[serde(default)]
    about: Option<String>,
    /// Absent leaves the colour as it is. There is no "clear" here: every
    /// account always has one, defaulting to an index derived from the
    /// account id (see `to_dtos`), so there is nothing meaningful to clear
    /// back to. An index outside the closed colour set is a 400 rather than
    /// clamped, per [`validate_profile_color`].
    #[serde(default)]
    profile_color: Option<i64>,
    /// A custom colour as 0xRRGGBB. A `profile_color` sent without it drops
    /// back to that preset, which is also how an older client clears it.
    #[serde(default)]
    profile_color_rgb: Option<i64>,
    #[serde(flatten)]
    look: LookRequest,
}

#[derive(Deserialize)]
struct ListUsersParams {
    ids: Option<String>,
}

// --- Handlers: /me ---

async fn get_me(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
) -> Result<Json<MeDto>, ApiError> {
    let user = state
        .store
        .user_profile(ctx.user_id)
        .await?
        .ok_or(ApiError::Unauthorized)?;
    // First, so an owner handed on just now already holds everything in `permissions`.
    let is_owner = super::space_owner::settled_owner(&state).await? == Some(ctx.user_id);
    let permissions = state.store.base_permissions(ctx.user_id).await?;
    let timeout = state.store.member_timeout(ctx.user_id).await?;
    let visibility = state.store.presence_visibility(ctx.user_id).await?;
    let held = state.store.roles_for_users(&[ctx.user_id]).await?;
    let held = held
        .into_iter()
        .next()
        .map(|(_, roles)| roles)
        .unwrap_or_default();
    Ok(Json(MeDto {
        id: user.id.to_string(),
        username: user.username,
        display_name: user.display_name,
        created_at: user.created_at,
        avatar_updated_at: user.avatar_updated_at,
        banner_updated_at: user.banner_updated_at,
        call_tile_picture_updated_at: user.call_tile_picture_updated_at,
        permissions: permissions.bits(),
        roles: held.iter().map(|role| role.name.clone()).collect(),
        role_ids: held.iter().map(|role| role.id.to_string()).collect(),
        role_colors: held.iter().map(|role| role.color).collect(),
        role_colors_rgb: held.iter().map(|role| role.color_rgb).collect(),
        timed_out_until: timeout.as_ref().map(|t| t.until),
        timeout_reason: timeout.and_then(|t| t.reason),
        status_text: user.status_text,
        pronouns: user.pronouns,
        about: user.about,
        profile_color: user
            .profile_color
            .unwrap_or_else(|| default_profile_color(user.id)),
        profile_color_rgb: user.profile_color_rgb,
        look: user.look.into(),
        presence_visibility: visibility.unwrap_or_default().as_str().to_owned(),
        bot_prefix: state.store.bot_prefix(ctx.user_id).await?,
        is_owner,
        top_role_position: super::role_ladder::top_position(&state, ctx.user_id).await?,
        trial: state.store.is_trial_account(ctx.user_id).await?,
        new_account_seconds_left: state.store.new_account_seconds_left(ctx.user_id).await?,
    }))
}

async fn update_me(
    AuthedLimited(ctx): AuthedLimited<PROFILE_EDIT>,
    State(state): State<AppState>,
    Json(req): Json<UpdateMeRequest>,
) -> Result<Json<UserDto>, ApiError> {
    // Not the join gate too: the welcome steps fill in a profile before the rules are read.
    require_not_timed_out(&state, ctx.user_id).await?;

    let display_name = req.display_name.as_deref().map(str::trim);
    if let Some(display_name) = display_name {
        validate_label(display_name, "display_name must be 1 to 64 characters")?;
    }
    let status_text = req
        .status_text
        .as_deref()
        .map(validate_status_text)
        .transpose()?;
    let pronouns = req.pronouns.as_deref().map(validate_pronouns).transpose()?;
    let about = req.about.as_deref().map(validate_about).transpose()?;
    let profile_color = req.profile_color.map(validate_profile_color).transpose()?;
    let profile_color_rgb = match req.profile_color_rgb {
        Some(rgb) => Some(Some(validate_profile_color_rgb(rgb)?)),
        None => profile_color.map(|_| None),
    };
    let look = req.look.validated()?;
    if display_name.is_none()
        && status_text.is_none()
        && pronouns.is_none()
        && about.is_none()
        && profile_color.is_none()
        && profile_color_rgb.is_none()
        && look == ProfileLook::default()
    {
        return Err(ApiError::BadRequest("nothing to update"));
    }

    let shown: Vec<&str> = [req.display_name.as_deref(), req.status_text.as_deref()]
        .into_iter()
        .chain([req.pronouns.as_deref(), req.about.as_deref()])
        .flatten()
        .collect();
    new_account::ask(&state, ctx.user_id, Act::Show(&shown)).await?;
    let before = state.store.user_profile(ctx.user_id).await?;
    let has_picture = before
        .as_ref()
        .is_some_and(|user| user.call_tile_picture_updated_at.is_some());
    if look.call_tile == Some(CallTile::Picture) && !has_picture {
        return Err(ApiError::BadRequest(
            "upload a picture for your call tile first",
        ));
    }
    let user = state
        .store
        .update_profile(
            ctx.user_id,
            crate::store::ProfileUpdate {
                display_name,
                status_text: status_text.as_ref().map(|s| s.as_deref()),
                pronouns: pronouns.as_ref().map(|s| s.as_deref()),
                about: about.as_ref().map(|s| s.as_deref()),
                profile_color,
                profile_color_rgb,
                look,
            },
        )
        .await?
        .ok_or(ApiError::Unauthorized)?;
    // A no-op edit announces nothing: every connected client would refetch an unchanged profile.
    if before.as_ref() != Some(&user) {
        super::joining::profile_changed(&state, ctx.user_id).await;
    }
    Ok(Json(to_dto(&state.store, user).await?))
}

// --- Handlers: /users ---

async fn get_user(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    Path(user_id): Path<String>,
    State(state): State<AppState>,
) -> Result<Json<UserDto>, ApiError> {
    let user_id = UserId(parse_uuid(&user_id)?);
    let user = state
        .store
        .user_profile(user_id)
        .await?
        .ok_or(ApiError::NotFound("user not found"))?;
    super::joining::require_shown(&state, ctx.user_id, user_id).await?;
    Ok(Json(to_dto(&state.store, user).await?))
}

/// Batch profile lookup. A missing id (never existed, or deleted) is simply
/// absent from the result rather than reported, so the response may be
/// shorter than the request; the caller matches by id.
async fn list_users(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    Query(params): Query<ListUsersParams>,
    State(state): State<AppState>,
) -> Result<Json<Vec<UserDto>>, ApiError> {
    let raw = params.ids.unwrap_or_default();
    let mut ids = Vec::new();
    for part in raw.split(',') {
        let part = part.trim();
        if part.is_empty() {
            continue;
        }
        if ids.len() >= MAX_USER_BATCH {
            return Err(ApiError::BadRequest("too many ids requested"));
        }
        ids.push(UserId(parse_uuid(part)?));
    }

    let mut users = state.store.user_profiles(&ids).await?;
    let hidden = super::joining::hidden_from(&state, ctx.user_id, &ids).await?;
    users.retain(|user| !hidden.contains(&user.id));
    Ok(Json(to_dtos(&state.store, users).await?))
}
