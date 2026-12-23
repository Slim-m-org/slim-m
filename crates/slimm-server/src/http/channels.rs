// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Channel routes: list, create, rename, and soft-delete.
//!
//! Listing is filtered per caller, so a channel you cannot view is simply not
//! in your list. Every mutation - create, rename, delete - checks
//! MANAGE_CHANNELS at the deployment level (like [`Store::base_permissions`],
//! not [`Store::has_permission`]), which on a fresh deployment only the
//! bootstrap admin holds. A per-channel overwrite is deliberately not
//! consulted here: a channel-scoped check would make a delete of an
//! already-deleted channel indistinguishable from "no permission" (a deleted
//! channel evaluates to no permissions at all), breaking the idempotency a
//! retry needs. The base check also still hides which ids are real from
//! anyone without MANAGE_CHANNELS, which is the population that check is
//! actually protecting against; an existing channel manager is not an
//! attacker this needs to hide anything from.

use std::sync::Arc;

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::middleware::from_fn;
use axum::routing::{get, patch, post};
use serde::Deserialize;

use self::channel_discard::discard_hidden_canvas;
pub(crate) use self::channel_dto::ChannelDto;
use self::channel_slow_mode::validate_slow_mode_seconds;
use self::channel_update_checks::{KindSensitive, names_only};
use self::channel_validation::{
    CreateFlags, canvas_enabled_at_create, validate_channel_name, validate_channel_topic,
    validate_create_kind, validate_default_notification, validate_user_limit,
    voice_enabled_at_create,
};
use super::AppState;
use super::category_sight::CategorySight;
use super::error::ApiError;
use super::extract::{AUTHED_READ, Authed, AuthedLimited, Json, WRITE, enforce};
use super::first_overwrites;
use super::messages::parse_uuid;
use super::overwrites::BatchOverwriteEntry;
use super::post_commit::run_to_completion;
use super::private_threads::made_private_thread;
use crate::hub::Event;
use crate::ids::{ChannelCategoryId, ChannelId, UserId};
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::store::{
    Audience, Beginning, ChannelDefaults, ChannelPatch, CreateChannelError, DM_CHANNEL_KIND,
    DeleteChannelError, NewChannel, VOICE_CHANNEL_KIND,
};
use crate::voice::VoiceError;

pub(super) mod channel_discard;
pub(super) mod channel_dto;
pub(super) mod channel_notification_prefs;
pub(super) mod channel_order;
pub(super) mod channel_permissions;
pub(super) mod channel_retention;
pub(super) mod channel_slow_mode;
pub(super) mod channel_update_checks;
pub(super) mod channel_validation;

/// Room for the most overwrites a new channel may bring.
const CHANNEL_BODY_LIMIT: usize = 16 * 1024;

/// The channel routes, mounted by [`super::router`].
pub fn routes() -> Router<AppState> {
    Router::new()
        .route(
            "/channels",
            get(list).merge(post(create).layer(from_fn(run_to_completion))),
        )
        .route("/channels/{channel_id}", patch(update).delete(delete))
        .layer(DefaultBodyLimit::max(CHANNEL_BODY_LIMIT))
}

#[derive(Deserialize)]
struct CreateRequest {
    /// Client-generated UUIDv7 that makes the create idempotent on retry.
    /// Absent means the server mints one and this is always a fresh create.
    id: Option<String>,
    name: String,
    /// "text", "voice" or "canvas"; defaults to text.
    kind: Option<String>,
    /// The rail section to file this channel under, or absent for
    /// uncategorised. Lets a client create straight into the category a
    /// person asked from, rather than creating uncategorised and following
    /// up with a reorder - two calls whose second one can fail on its own
    /// and leave the channel somewhere nobody chose. A category that does
    /// not exist is a 400, never a silent fall back to uncategorised.
    #[serde(default)]
    category_id: Option<String>,
    /// True to deny `@everyone` VIEW_CHANNEL here and grant it only to the
    /// creator, closing the window a create-then-restrict two-step leaves
    /// open where the channel exists and is visible to everyone before a
    /// follow-up edit narrows it. Absent or false creates a channel visible
    /// to `@everyone` as usual. Requires MANAGE_ROLES in addition to the
    /// MANAGE_CHANNELS this route already needs - see `create`'s own doc for
    /// why. No role picker: others are added afterwards through the existing
    /// channel-permissions surface.
    #[serde(default)]
    restricted: Option<bool>,
    /// True creates a voice channel that starts every join with the mic off.
    /// Absent or false leaves the default off.
    #[serde(default)]
    join_muted: Option<bool>,
    /// True creates a voice lobby that makes a room per person (decision 0065).
    #[serde(default)]
    creates_rooms: Option<bool>,
    /// Voice only: whether the call has a board. Absent means on, so a client that never heard of it keeps today's channel.
    #[serde(default)]
    canvas_enabled: Option<bool>,
    /// Canvas only: whether the board has a call. Absent means off.
    #[serde(default)]
    voice_enabled: Option<bool>,
    /// The notification level members get here until they choose their own.
    /// Absent means `everything`. Needs MANAGE_CHANNELS like the rest of create.
    #[serde(default)]
    default_notification: Option<String>,
    /// Who sees and does what here from the first moment, in place of the category's rows.
    /// Needs MANAGE_ROLES as well; see [`first_overwrites`].
    #[serde(default)]
    overwrites: Option<Vec<BatchOverwriteEntry>>,
    #[serde(default)]
    topic: Option<String>,
    #[serde(default)]
    slow_mode_seconds: Option<i64>,
    /// Voice only: the most people in the call, 0 for no limit.
    #[serde(default)]
    user_limit: Option<i64>,
}

#[derive(Deserialize)]
struct UpdateChannelRequest {
    /// Absent leaves the name unchanged - both fields on this request are
    /// optional, the same "at least one, absent means untouched" convention
    /// `roles::UpdateRoleRequest` uses for its own two optional fields.
    #[serde(default)]
    name: Option<String>,
    /// Absent leaves the topic unchanged; present (even as an empty or
    /// whitespace-only string) replaces it, clearing it back to `None` if the
    /// trimmed value is blank - see [`validate_channel_topic`].
    #[serde(default)]
    topic: Option<String>,
    /// Absent leaves the slow-mode interval unchanged; present replaces it.
    /// 0 turns slow mode off. Refused, not clamped, outside
    /// `0..=SLOW_MODE_MAX_SECONDS` - see [`validate_slow_mode_seconds`].
    #[serde(default)]
    slow_mode_seconds: Option<i64>,
    /// Absent leaves the join-muted default unchanged; present replaces it.
    #[serde(default)]
    join_muted: Option<bool>,
    /// Absent leaves the default notification level unchanged; members' own
    /// choices are never rewritten.
    #[serde(default)]
    default_notification: Option<String>,
    /// Voice only: makes this channel a lobby for temporary rooms.
    #[serde(default)]
    creates_rooms: Option<bool>,
    /// Voice only: the most people in the call, 0 for no limit.
    #[serde(default)]
    user_limit: Option<i64>,
    /// Voice only: whether the call has a board. Turning it off hides the board and deletes nothing.
    #[serde(default)]
    canvas_enabled: Option<bool>,
    /// Canvas only: whether the board has a call. Turning it off ends the call.
    #[serde(default)]
    voice_enabled: Option<bool>,
    /// Voice only, while the canvas is off: removes everything on the hidden board, locked objects too.
    /// Needs `MANAGE_CANVAS` here as well. `false` means absent.
    #[serde(default)]
    discard_canvas: Option<bool>,
}

/// Lists the channels the caller can view. One batched store call: the
/// per-channel has_permission loop this replaces cost 1 + 4C queries.
///
/// Answers a plain array, exactly as it always has: the wire is
/// additive-only, and a live deployment auto-updating from `latest` while
/// its phones update on their own TestFlight/Play schedule means reshaping
/// this response would break every client that has not updated yet. Every
/// live category is at `GET /categories` instead - a new route is additive,
/// folding the list into this one's body is not.
///
/// Each row's `permissions` and `restricted` ride along free:
/// `visible_channels_with_permissions` already evaluates the full bitmask to
/// decide VIEW_CHANNEL membership and `@everyone`'s own view of the channel
/// alongside it, so carrying both into the response is a change to what
/// gets kept, not a new query.
async fn list(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
) -> Result<Json<Vec<ChannelDto>>, ApiError> {
    let visible = state
        .store
        .visible_channels_with_permissions(ctx.user_id)
        .await?
        .into_iter()
        .map(|(channel, permissions, restricted)| ChannelDto {
            permissions: Some(permissions.bits()),
            restricted: Some(restricted),
            ..ChannelDto::from(channel)
        })
        .collect();
    Ok(Json(visible))
}

/// Creates a channel. Requires MANAGE_CHANNELS at the deployment level, and,
/// only when `restricted` is set, MANAGE_ROLES as well: writing the
/// overwrites a private channel needs is a permissions edit, and a
/// MANAGE_CHANNELS holder without MANAGE_ROLES must not gain a new way to do
/// that just because it happens at create time. Denying `@everyone` and
/// granting the creator escalates nothing the creator lacks, so this is not
/// the privilege-escalation case `set_role_overwrite`'s callers otherwise
/// guard against.
async fn create(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    Json(req): Json<CreateRequest>,
) -> Result<Json<ChannelDto>, ApiError> {
    // Charged like rename and delete, which both do; create was the one write
    // in this file that was not, so it could be looped without limit.
    let base_permissions = state.store.base_permissions(ctx.user_id).await?;
    if !base_permissions.contains(Permissions::MANAGE_CHANNELS) {
        return Err(ApiError::Forbidden);
    }

    let name = validate_channel_name(&req.name)?;
    let kind = req.kind.as_deref().unwrap_or("text");
    validate_create_kind(
        kind,
        &CreateFlags {
            join_muted: req.join_muted,
            creates_rooms: req.creates_rooms,
            canvas_enabled: req.canvas_enabled,
            voice_enabled: req.voice_enabled,
        },
    )?;
    let default_notification = req
        .default_notification
        .as_deref()
        .map(validate_default_notification)
        .transpose()?
        .unwrap_or_default();
    let id = req
        .id
        .as_deref()
        .map(|raw| parse_uuid(raw).map(ChannelId))
        .transpose()?
        .unwrap_or_else(ChannelId::generate);

    let category_id = req
        .category_id
        .as_deref()
        .map(|raw| parse_uuid(raw).map(ChannelCategoryId))
        .transpose()?;

    let restricted = req.restricted.unwrap_or(false);
    if restricted && !base_permissions.contains(Permissions::MANAGE_ROLES) {
        return Err(ApiError::Forbidden);
    }
    if restricted && req.overwrites.is_some() {
        return Err(ApiError::BadRequest(
            "restricted and overwrites cannot be asked for together",
        ));
    }
    let topic = req.topic.as_deref().map(validate_channel_topic);
    let topic = topic.transpose()?.flatten();
    let slow_mode_seconds = validate_slow_mode_seconds(req.slow_mode_seconds.unwrap_or(0))?;
    let user_limit = validate_user_limit(req.user_limit.unwrap_or(0))?;
    if user_limit != 0 && kind != VOICE_CHANNEL_KIND {
        return Err(ApiError::BadRequest(
            "user_limit only applies to a voice channel",
        ));
    }
    let rows = match &req.overwrites {
        Some(asked) => {
            Some(first_overwrites::judge(&state, ctx.user_id, base_permissions, asked).await?)
        }
        None => None,
    };
    let audience = match (&rows, restricted) {
        (Some(rows), _) => Audience::Rows(rows),
        (None, true) => Audience::PrivateTo(ctx.user_id),
        (None, false) => Audience::Inherited,
    };
    if let Some(category) = category_id
        && CategorySight::of(&state, ctx.user_id)
            .await?
            .shuts(category)
    {
        return Err(CreateChannelError::UnknownCategory.into());
    }

    // A retry answers the stored row, which must not hand a hidden channel's name to someone else.
    let stored = state.store.channel_including_deleted(id).await?;
    if stored.is_some() && !sees_channel(&state, ctx.user_id, base_permissions, id).await? {
        return Err(CreateChannelError::IdConflict.into());
    }

    let created = state
        .store
        .create_channel_begun(
            &NewChannel {
                id,
                name,
                kind,
                category_id,
                defaults: ChannelDefaults {
                    join_muted: req.join_muted == Some(true),
                    creates_rooms: req.creates_rooms == Some(true),
                    canvas_enabled: canvas_enabled_at_create(kind, req.canvas_enabled),
                    voice_enabled: voice_enabled_at_create(kind, req.voice_enabled),
                    notification: default_notification,
                },
            },
            &Beginning {
                audience,
                topic: topic.as_deref(),
                slow_mode_seconds,
                user_limit,
            },
        )
        .await?;
    let channel = created.channel;
    let restricted = state.store.channel_restricted(channel.id).await?;
    // An idempotent retry must not fan out again; see the note on `CreatedChannel::fresh`.
    if created.fresh {
        state
            .hub
            .publish(Event::ChannelCreated(Arc::new(channel.clone()), restricted));
    }
    Ok(Json(ChannelDto::with_restricted(channel, restricted)))
}

/// MANAGE_CHANNELS at the deployment level, and sight of the channel itself: a
/// manager shut out of a private channel gets the 404 a missing one gets, so
/// they can neither change it nor read its name and topic back. Judged on the
/// row as it was before a delete, so a retry still succeeds. A direct message
/// is never managed here, by a party or by an administrator: it answers 404 too.
pub(in crate::http) async fn require_manager_who_sees(
    state: &AppState,
    user_id: UserId,
    channel_id: ChannelId,
) -> Result<(), ApiError> {
    let base = state.store.base_permissions(user_id).await?;
    if !base.contains(Permissions::MANAGE_CHANNELS) {
        return Err(ApiError::Forbidden);
    }
    let missing = ApiError::NotFound("channel not found");
    let row = state.store.channel_including_deleted(channel_id).await?;
    if row.is_none_or(|channel| channel.kind == DM_CHANNEL_KIND) {
        return Err(missing);
    }
    match sees_channel(state, user_id, base, channel_id).await? {
        true => Ok(()),
        false => Err(missing),
    }
}

/// An administrator sees every other channel, one whose thread parent is gone included.
async fn sees_channel(
    state: &AppState,
    user_id: UserId,
    base: Permissions,
    channel_id: ChannelId,
) -> Result<bool, ApiError> {
    if base.contains(Permissions::ADMINISTRATOR) {
        return Ok(true);
    }
    Ok(state
        .store
        .viewed_channel_before_delete(user_id, channel_id)
        .await?)
}

/// Updates a channel's settings (see `UpdateChannelRequest`).
/// Requires [`require_manager_who_sees`] - the same gate `delete` uses, not a
/// new one for the topic or slow-mode half of this route. Whoever started a
/// private thread may also name it.
async fn update(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
    Json(req): Json<UpdateChannelRequest>,
) -> Result<Json<ChannelDto>, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    if !(names_only(&req) && made_private_thread(&state, ctx.user_id, channel_id).await?) {
        require_manager_who_sees(&state, ctx.user_id, channel_id).await?;
    }

    let name = req.name.as_deref().map(validate_channel_name).transpose()?;
    let topic = req
        .topic
        .as_deref()
        .map(validate_channel_topic)
        .transpose()?;
    let slow_mode_seconds = req
        .slow_mode_seconds
        .map(validate_slow_mode_seconds)
        .transpose()?;
    let user_limit = req.user_limit.map(validate_user_limit).transpose()?;
    let default_notification = req
        .default_notification
        .as_deref()
        .map(validate_default_notification)
        .transpose()?;
    let kind_sensitive = KindSensitive::of(&req, user_limit);
    if name.is_none()
        && topic.is_none()
        && slow_mode_seconds.is_none()
        && req.join_muted.is_none()
        && default_notification.is_none()
        && req.creates_rooms.is_none()
        && user_limit.is_none()
        && !kind_sensitive.toggles()
    {
        return Err(ApiError::BadRequest("nothing to update"));
    }
    if kind_sensitive.needs_channel() {
        let current = state
            .store
            .channel(channel_id)
            .await?
            .ok_or(ApiError::NotFound("channel not found"))?;
        kind_sensitive.check(&state, ctx.user_id, &current).await?;
    }

    let patch = ChannelPatch {
        name,
        topic: topic.as_ref().map(|t| t.as_deref()),
        slow_mode_seconds,
        join_muted: req.join_muted,
        default_notification,
        creates_rooms: req.creates_rooms,
        user_limit,
        room_locked: None,
        canvas_enabled: req.canvas_enabled,
        voice_enabled: req.voice_enabled,
    };
    let channel = if kind_sensitive.discard {
        discard_hidden_canvas(&state, channel_id, patch, ctx.user_id).await?
    } else {
        state
            .store
            .update_channel_settings(channel_id, patch)
            .await?
            .ok_or(ApiError::NotFound("channel not found"))?
    };
    // Read after the change has committed, so a failure must not stop the announcement or the call's end.
    let restricted = state
        .store
        .channel_restricted(channel_id)
        .await
        .unwrap_or_else(|err| {
            tracing::warn!(%err, channel = %channel_id, "updated, but could not read its visibility");
            true
        });
    state
        .hub
        .publish(Event::ChannelUpdated(Arc::new(channel.clone()), restricted));
    // After the publish, so clients already know the board is shut when its roster is dropped.
    if req.canvas_enabled == Some(false) {
        state.hub.canvas_viewers().close_channel(channel_id);
    }
    // Last, so a slow SFU delays nobody's news of the change.
    if req.voice_enabled == Some(false) {
        end_voice_room(&state, channel_id).await;
    }
    Ok(Json(ChannelDto::with_restricted(channel, restricted)))
}

/// Soft-deletes a channel. Requires [`require_manager_who_sees`].
///
/// Refuses to delete the deployment's last live channel: with zero channels
/// left nobody has anywhere to land, which is exactly why bootstrap seeds a
/// `general` channel for a fresh deployment in the first place. A second
/// delete of an already-deleted channel is not an error, matching the rest of
/// this API's delete verbs; a channel id that was never real is a plain 404,
/// same as it would be for any other resource a manager is allowed to see.
///
/// The gate reads the row regardless of `deleted_at`, because telling "already
/// gone" apart from "never existed" is what makes that retry succeed, and it
/// answers 404 for a DM: the store refuses one too, but only as "no rows
/// matched", which this handler would report as the last-channel conflict.
async fn delete(
    Authed(ctx): Authed,
    parts: Parts,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    require_manager_who_sees(&state, ctx.user_id, channel_id).await?;

    let private = state.store.private_threads_under(channel_id).await?;
    match state.store.delete_channel(channel_id).await {
        Ok(deleted) => {
            super::module_rooms::end_channel(&state, channel_id);
            // Only a genuine delete is worth publishing; a retry changes nothing.
            if deleted {
                // They went with it, and are told of first, while clients still know where they were.
                for &channel_id in &private {
                    super::module_rooms::end_channel(&state, channel_id);
                    state.hub.publish(Event::ChannelDeleted { channel_id });
                }
                state.hub.publish(Event::ChannelDeleted { channel_id });
            }
            // After the news, which must not wait for a slow SFU, and before the purge of what the call said.
            end_voice_room(&state, channel_id).await;
            if deleted {
                forget_transcripts_in_background(&state, channel_id);
                for thread in private {
                    end_voice_room(&state, thread).await;
                    forget_transcripts_in_background(&state, thread);
                }
            }
            Ok(StatusCode::NO_CONTENT)
        }
        Err(DeleteChannelError::LastChannel) => Err(ApiError::Conflict(
            "cannot delete the deployment's last channel",
        )),
        Err(DeleteChannelError::Internal(e)) => Err(e.into()),
    }
}

/// Purges a deleted channel's transcripts after the response; the sweep covers a failure.
pub(super) fn forget_transcripts_in_background(state: &AppState, channel_id: ChannelId) {
    let store = state.store.clone();
    tokio::spawn(async move { store.forget_call_transcripts(channel_id).await });
}

/// Ends any voice room the deleted channel was still hosting.
///
/// A LiveKit token is a bearer credential this server cannot revoke, so
/// deleting the channel row on its own left a live call running in a channel
/// that no longer existed, with every participant free to stay and anybody
/// holding an unexpired token free to rejoin it.
///
/// Called for every deleted channel rather than only a `voice` one, and on an
/// idempotent retry as well as a genuine delete: the end state this wants is
/// "no room", which is already true for a channel that never had one, and a
/// retry is the natural second chance if the first attempt could not reach
/// the SFU.
pub(super) async fn end_voice_room(state: &AppState, channel_id: ChannelId) {
    match state.voice.delete_room(channel_id).await {
        // No SFU configured at all: there is no room to end.
        Ok(()) | Err(VoiceError::Unavailable) => {}
        Err(VoiceError::Internal(err)) => {
            tracing::warn!(%err, "could not end the deleted channel's voice room");
        }
    }
}
