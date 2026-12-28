// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Direct-message conversations: listing the caller's own, opening (or
//! returning) the one with another user - or, naming yourself, your own
//! personal space - and closing one out of the caller's own list (see
//! `crate::store::dms`).
//!
//! A DM is a channel under the hood (kind `dm`), so once one is open, every
//! other message operation - send, list, edit, delete, react, search, mark
//! read, sync, and the WebSocket fan-out - already works against it through
//! the ordinary `/channels/{channelId}/...` routes with no code of its own:
//! see `crate::store::dms` for why that channel's permissions do not run
//! through the deployment's role/overwrite evaluator. This module only
//! covers what is specific to a DM rather than any channel: discovering the
//! conversation list, and turning a target user id into a channel id.

use std::collections::HashSet;

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::routing::{get, post};
use serde::Serialize;

use super::AppState;
use super::error::ApiError;
use super::extract::{AUTHED_READ, Authed, AuthedLimited, Json, enforce};
use super::messages::parse_uuid;
use super::new_account::{self, Act};
use super::participant::require_participant;
use crate::ids::{ChannelId, UserId};
use crate::presence::Visibility;
use crate::ratelimit::Class;
use crate::store::{DmConversation, OpenDmError, User};

const BODY_LIMIT: usize = 1024;

/// The direct-message routes, mounted by [`super::router`].
pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/dms", get(list))
        .route("/dms/{user_id}", post(open).delete(hide))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

// --- Wire types ---

#[derive(Serialize)]
pub(super) struct DmConversationDto {
    channel_id: String,
    user: ParticipantDto,
    unread: i64,
    created_at: i64,
    /// Present only for a group DM; `user` is then its first other participant.
    #[serde(skip_serializing_if = "Option::is_none")]
    group: Option<GroupDto>,
    /// On the list only: somebody else is in a call there.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    in_call: bool,
}

#[derive(Serialize)]
struct GroupDto {
    /// The custom name, or `null` when each client shows the default.
    name: Option<String>,
    /// Every participant, the caller included.
    members: Vec<ParticipantDto>,
}

/// The other participant's public profile. The same narrow shape
/// `/users/{userId}` returns, redeclared here rather than shared: the two
/// modules have no reason to stay in lockstep beyond happening to agree on
/// what a public profile looks like today.
#[derive(Serialize)]
struct ParticipantDto {
    id: String,
    username: String,
    display_name: String,
    created_at: i64,
    avatar_updated_at: Option<i64>,
}

impl From<User> for ParticipantDto {
    fn from(user: User) -> Self {
        Self {
            id: user.id.to_string(),
            username: user.username,
            display_name: user.display_name,
            created_at: user.created_at,
            avatar_updated_at: user.avatar_updated_at,
        }
    }
}

impl From<DmConversation> for DmConversationDto {
    fn from(conversation: DmConversation) -> Self {
        Self {
            channel_id: conversation.channel_id.to_string(),
            user: conversation.other.into(),
            unread: conversation.unread,
            created_at: conversation.created_at,
            group: conversation.group.map(|group| GroupDto {
                name: group.name,
                members: group.members.into_iter().map(Into::into).collect(),
            }),
            in_call: false,
        }
    }
}

// --- Handlers ---

/// Lists the caller's DM conversations, most recently active first.
async fn list(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
) -> Result<Json<Vec<DmConversationDto>>, ApiError> {
    let conversations = state.store.list_dm_conversations(ctx.user_id).await?;
    let calling = channels_with_a_call(&state, ctx.user_id, &conversations).await?;
    let mut listed = with_nicknames(&state, conversations).await?;
    for (dto, is_calling) in listed.iter_mut().zip(calling) {
        dto.in_call = is_calling;
    }
    Ok(Json(listed))
}

/// For each conversation, whether somebody other than `viewer` is in its call. Whoever appears
/// offline is left out, as the roster leaves them out.
async fn channels_with_a_call(
    state: &AppState,
    viewer: UserId,
    conversations: &[DmConversation],
) -> Result<Vec<bool>, ApiError> {
    let mut beating = state.voice.beating();
    beating.retain(|&(user_id, channel_id)| {
        user_id != viewer && conversations.iter().any(|c| c.channel_id == channel_id)
    });
    let callers: Vec<UserId> = beating.iter().map(|&(user_id, _)| user_id).collect();
    let visibilities = state.store.presence_visibility_many(&callers).await?;
    beating.retain(|(user_id, _)| visibilities.get(user_id) != Some(&Visibility::Hidden));
    let calling: HashSet<ChannelId> = beating.into_iter().map(|(_, channel)| channel).collect();
    Ok(conversations
        .iter()
        .map(|c| calling.contains(&c.channel_id))
        .collect())
}

/// Renders conversations with the nicknames set in this space in place of display names.
pub(super) async fn with_nicknames(
    state: &AppState,
    mut conversations: Vec<DmConversation>,
) -> Result<Vec<DmConversationDto>, ApiError> {
    let ids: Vec<UserId> = conversations
        .iter()
        .flat_map(|c| {
            let members = c.group.iter().flat_map(|g| g.members.iter());
            std::iter::once(&c.other).chain(members).map(|user| user.id)
        })
        .collect();
    let nicknames = state.store.nicknames_for(&ids).await?;
    for conversation in &mut conversations {
        let members = conversation
            .group
            .iter_mut()
            .flat_map(|group| group.members.iter_mut());
        for user in std::iter::once(&mut conversation.other).chain(members) {
            if let Some(nickname) = nicknames.get(&user.id) {
                user.display_name.clone_from(nickname);
            }
        }
    }
    Ok(conversations
        .into_iter()
        .map(DmConversationDto::from)
        .collect())
}

/// Opens (or returns) the DM channel with another user, or - passing the
/// caller's own id - their personal space.
///
/// Idempotent and race-safe on the store side (see
/// [`crate::store::Store::open_dm`]), so two clients opening the same pair at
/// once converge on one channel rather than creating two.
async fn open(
    Authed(ctx): Authed,
    parts: Parts,
    Path(user_id): Path<String>,
    State(state): State<AppState>,
) -> Result<Json<DmConversationDto>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    let target = UserId(parse_uuid(&user_id)?);
    require_participant(&state, ctx.user_id).await?;

    if target != ctx.user_id
        && state.store.is_trial_account(ctx.user_id).await?
        && !state.store.dm_started_by(target, ctx.user_id).await?
    {
        return Err(ApiError::ForbiddenBecause(
            "a trial account can only reply to someone who messaged it first",
        ));
    }

    new_account::ask(&state, ctx.user_id, Act::Reach(&[target])).await?;

    let store = &state.store;
    if !store.has_dm_with(ctx.user_id, target).await? && store.is_bot(ctx.user_id).await? {
        enforce(&state, &parts, Some(&ctx), Class::BotNewDm)?;
    }
    let channel = match store.open_dm(ctx.user_id, target).await {
        Ok(channel) => channel,
        Err(OpenDmError::UserNotFound) => return Err(ApiError::NotFound("user not found")),
        // The same answer whichever direction blocked, so a caller learns
        // only that the DM is refused, never who blocked whom.
        Err(OpenDmError::Blocked) => return Err(ApiError::Forbidden),
        Err(OpenDmError::Internal(e)) => return Err(e.into()),
    };

    let mut other = state
        .store
        .user_profile(target)
        .await?
        .ok_or(ApiError::NotFound("user not found"))?;
    if let Some(nickname) = state.store.nicknames_for(&[target]).await?.remove(&target) {
        other.display_name = nickname;
    }
    let unread = state.store.unread_count(ctx.user_id, channel.id).await?;
    Ok(Json(DmConversationDto {
        channel_id: channel.id.to_string(),
        user: other.into(),
        unread,
        created_at: channel.created_at,
        group: None,
        in_call: false,
    }))
}

/// Closes a DM out of the caller's own sidebar - a per-viewer hide, never a
/// delete: no message is touched, and the other participant's own list is
/// unaffected (see [`crate::store::Store::hide_dm_conversation`]).
///
/// Idempotent, and a no-op rather than a `404` when the pair has no channel:
/// the caller asked for "not in my list", which is already true.
async fn hide(
    Authed(ctx): Authed,
    parts: Parts,
    Path(user_id): Path<String>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    let target = UserId(parse_uuid(&user_id)?);
    state
        .store
        .hide_dm_conversation(ctx.user_id, target)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}
