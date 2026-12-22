// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Group DM routes (docs/decisions/0095): start a group, add a person, leave,
//! rename, and delete for everyone. A group is a DM channel, so messages, calls and sync use the
//! ordinary `/channels/{channelId}/...` routes; the roster is what lives here.

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::middleware::from_fn;
use axum::routing::{patch, post};
use serde::Deserialize;

use super::AppState;
use super::channels::channel_validation::validate_channel_name;
use super::dms::{DmConversationDto, with_nicknames};
use super::error::ApiError;
use super::extract::{Authed, AuthedLimited, Json, WRITE, enforce};
use super::messages::parse_uuid;
use super::participant::require_participant;
use super::post_commit::run_to_completion;
use super::voice::voice_ring::finish_call;
use crate::hub::Event;
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::store::{GroupDmError, LeftGroup};
use crate::voice::VoiceError;

const BODY_LIMIT: usize = 4 * 1024;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route(
            "/dms/groups",
            post(create).layer(from_fn(run_to_completion)),
        )
        .route(
            "/dms/groups/{channel_id}",
            patch(rename)
                .delete(delete)
                .layer(from_fn(run_to_completion)),
        )
        .route(
            "/dms/groups/{channel_id}/members",
            post(add_member).layer(from_fn(run_to_completion)),
        )
        .route(
            "/dms/groups/{channel_id}/leave",
            post(leave).layer(from_fn(run_to_completion)),
        )
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Deserialize)]
struct CreateRequest {
    /// The new channel's UUIDv7, so a retry finds the group it made.
    id: Option<String>,
    user_ids: Vec<String>,
    name: Option<String>,
}

#[derive(Deserialize)]
struct RenameRequest {
    /// `null` or empty goes back to the default name.
    name: Option<String>,
}

#[derive(Deserialize)]
struct AddRequest {
    user_id: String,
}

// The refusals below spell the sizes out, so moving a bound must move their words too.
const _: () = assert!(
    crate::store::GROUP_DM_MIN_PARTICIPANTS == 3 && crate::store::GROUP_DM_MAX_PARTICIPANTS == 10
);

impl From<GroupDmError> for ApiError {
    fn from(err: GroupDmError) -> Self {
        match err {
            GroupDmError::NotFound => ApiError::NotFound("no such group"),
            GroupDmError::UserNotFound => ApiError::NotFound("user not found"),
            // The same answer whoever blocked whom, so nobody learns another person's blocks.
            GroupDmError::Blocked => ApiError::ForbiddenBecause(
                "a block between two of these people stops them sharing a group",
            ),
            GroupDmError::BadSize => {
                ApiError::BadRequest("a group has 3 to 10 people, you included")
            }
            GroupDmError::Full => ApiError::Conflict("this group already has 10 people"),
            GroupDmError::TooManyGroups => {
                ApiError::Conflict("one of these people is already in too many groups")
            }
            GroupDmError::IdTaken => ApiError::Conflict("that id is already in use"),
            GroupDmError::Internal(e) => e.into(),
        }
    }
}

fn optional_name(name: Option<&str>) -> Result<Option<&str>, ApiError> {
    match name.map(str::trim) {
        None | Some("") => Ok(None),
        Some(_) => name.map(validate_channel_name).transpose(),
    }
}

async fn conversation(
    state: &AppState,
    user_id: UserId,
    channel_id: ChannelId,
) -> Result<Json<DmConversationDto>, ApiError> {
    let conversation = state
        .store
        .group_dm_conversation(user_id, channel_id)
        .await?;
    let mut rendered = with_nicknames(state, vec![conversation]).await?;
    Ok(Json(rendered.remove(0)))
}

const TRIAL_GROUP_REFUSED: &str = "trial accounts cannot start or grow a group message";

/// Starts a group DM with 2 to 9 other people.
async fn create(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    parts: Parts,
    State(state): State<AppState>,
    Json(req): Json<CreateRequest>,
) -> Result<(StatusCode, Json<DmConversationDto>), ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::GroupDmCreate)?;
    require_participant(&state, ctx.user_id).await?;
    super::trial_accounts::forbid_trial(&state, ctx.user_id, TRIAL_GROUP_REFUSED).await?;
    let name = optional_name(req.name.as_deref())?;
    let id = req
        .id
        .as_deref()
        .map(|id| parse_uuid(id).map(ChannelId))
        .transpose()?;
    // Bounded before parsing so a huge list cannot cost more than the body limit already allows.
    if req.user_ids.len() > crate::store::GROUP_DM_MAX_PARTICIPANTS {
        return Err(GroupDmError::BadSize.into());
    }
    let others = req
        .user_ids
        .iter()
        .map(|id| parse_uuid(id).map(UserId))
        .collect::<Result<Vec<_>, _>>()?;

    let (channel, created) = state
        .store
        .create_group_dm(ctx.user_id, &others, name, id)
        .await?;
    if created {
        state.hub.publish(Event::DmChanged {
            channel_id: channel.id,
        });
    }
    let status = if created {
        StatusCode::CREATED
    } else {
        StatusCode::OK
    };
    Ok((status, conversation(&state, ctx.user_id, channel.id).await?))
}

/// Adds one person to a group the caller is in.
async fn add_member(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
    Json(req): Json<AddRequest>,
) -> Result<Json<DmConversationDto>, ApiError> {
    require_participant(&state, ctx.user_id).await?;
    super::trial_accounts::forbid_trial(&state, ctx.user_id, TRIAL_GROUP_REFUSED).await?;
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let new_member = UserId(parse_uuid(&req.user_id)?);
    state
        .store
        .add_group_dm_member(ctx.user_id, channel_id, new_member)
        .await?;
    state.hub.publish(Event::DmChanged { channel_id });
    conversation(&state, ctx.user_id, channel_id).await
}

/// Sets or clears the group's custom name; any participant may.
async fn rename(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
    Json(req): Json<RenameRequest>,
) -> Result<Json<DmConversationDto>, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let name = optional_name(req.name.as_deref())?;
    // Roster, timeout and join gate in one answer; anyone short of it gets the not-found a stranger gets.
    if !state
        .store
        .has_permission(ctx.user_id, channel_id, Permissions::SEND_MESSAGES)
        .await?
    {
        return Err(GroupDmError::NotFound.into());
    }
    state
        .store
        .rename_group_dm(ctx.user_id, channel_id, name)
        .await?;
    state.hub.publish(Event::DmChanged { channel_id });
    conversation(&state, ctx.user_id, channel_id).await
}

/// Leaves a group. The rest keep it and its history; the last one out deletes it.
async fn leave(
    Authed(ctx): Authed,
    parts: Parts,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let outcome = state.store.leave_group_dm(ctx.user_id, channel_id).await?;
    if outcome == LeftGroup::AlreadyOut {
        return Ok(StatusCode::NO_CONTENT);
    }
    if outcome == LeftGroup::Remains {
        state.hub.publish(Event::DmChanged { channel_id });
    }
    // The leaver is off the roster now, so only this tells their other devices.
    state.hub.publish(Event::DmLeft {
        user_id: ctx.user_id,
        channel_id,
    });
    // Best effort and after the news: the roster change has committed, so a leaver must not stay on the call.
    match state
        .voice
        .remove_participant(channel_id, ctx.user_id)
        .await
    {
        Ok(()) => finish_call(&state, channel_id).await,
        Err(VoiceError::Unavailable) => {}
        Err(VoiceError::Internal(err)) => {
            tracing::warn!(%err, %channel_id, "could not remove a leaver from a group call");
        }
    }
    Ok(StatusCode::NO_CONTENT)
}

/// Deletes the group for everyone in it; any participant may, and a retry is a no-op.
async fn delete(
    Authed(ctx): Authed,
    parts: Parts,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    require_participant(&state, ctx.user_id).await?;
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let deleted = state.store.delete_group_dm(ctx.user_id, channel_id).await?;
    super::module_rooms::end_channel(&state, channel_id);
    if deleted {
        state.hub.publish(Event::ChannelDeleted { channel_id });
    }
    // After the news, which must not wait for a slow SFU, and before the purge of what the call said.
    super::channels::end_voice_room(&state, channel_id).await;
    if deleted {
        super::channels::forget_transcripts_in_background(&state, channel_id);
        // Prune now rather than at the next 6 hourly tick: the conversation is meant to be gone.
        let (store, media, hub) = (state.store.clone(), state.media.clone(), state.hub.clone());
        tokio::spawn(async move {
            crate::run_message_retention_sweep_pass(&store, &media, &hub).await;
        });
    }
    Ok(StatusCode::NO_CONTENT)
}
