// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Locking a thread, and who is in it.
//!
//! Being in a thread means being told of its replies, as everybody is who wrote in it. It shows
//! nobody a thread they could not see already. A locked thread takes no message but from those
//! who manage channels.

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::routing::{get, put};
use serde::{Deserialize, Serialize};

use super::AppState;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json, WRITE};
use super::messages::parse_uuid;
use super::participant::Participant;
use crate::hub::Event;
use crate::ids::{ChannelId, MessageId, UserId};
use crate::permissions::Permissions;

const BODY_LIMIT: usize = 1024;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/channels/{channel_id}/thread-lock", put(lock))
        .route("/channels/{channel_id}/thread-members", get(list))
        .route(
            "/channels/{channel_id}/thread-members/{user_id}",
            put(add).delete(remove),
        )
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

struct Thread {
    id: ChannelId,
    parent_message: MessageId,
    /// What the caller may do there.
    held: Permissions,
}

/// A thread the caller sees; one they do not and one that never was answer alike.
async fn thread(state: &AppState, caller: UserId, raw: &str) -> Result<Thread, ApiError> {
    let id = ChannelId(parse_uuid(raw)?);
    let held = state.store.permissions_in_channel(caller, id).await?;
    if !held.contains(Permissions::VIEW_CHANNEL) {
        return Err(ApiError::Forbidden);
    }
    let channel = state.store.channel(id).await?;
    let parent_message = channel
        .and_then(|channel| channel.parent_message_id)
        .ok_or(ApiError::BadRequest("the channel is not a thread"))?;
    Ok(Thread {
        id,
        parent_message,
        held,
    })
}

#[derive(Deserialize)]
struct LockRequest {
    locked: bool,
}

async fn lock(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
    Json(req): Json<LockRequest>,
) -> Result<StatusCode, ApiError> {
    let thread = thread(&state, ctx.user_id, &channel_id).await?;
    if !thread.held.contains(Permissions::MANAGE_CHANNELS) {
        return Err(ApiError::Forbidden);
    }
    if state.store.set_thread_lock(thread.id, req.locked).await? {
        state.hub.publish(Event::ThreadChanged {
            channel_id: thread.id,
        });
    }
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Serialize)]
struct ThreadMemberDto {
    user_id: String,
    joined_at: i64,
}

async fn list(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
) -> Result<Json<Vec<ThreadMemberDto>>, ApiError> {
    let thread = thread(&state, ctx.user_id, &channel_id).await?;
    let members = state.store.thread_members(thread.id, thread.parent_message);
    let members = members.await?.into_iter().map(|member| ThreadMemberDto {
        user_id: member.user_id.to_string(),
        joined_at: member.joined_at,
    });
    Ok(Json(members.collect()))
}

/// Joins, or brings in somebody else, who has to be a member that sees the thread anyway.
async fn add(
    Participant(ctx): Participant<WRITE>,
    Path((channel_id, user_id)): Path<(String, String)>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    let thread = thread(&state, ctx.user_id, &channel_id).await?;
    let user = UserId(parse_uuid(&user_id)?);
    if user != ctx.user_id {
        if !thread.held.contains(Permissions::SEND_MESSAGES) {
            return Err(ApiError::Forbidden);
        }
        let sees = state.store.is_member(user).await?
            && state
                .store
                .has_permission(user, thread.id, Permissions::VIEW_CHANNEL)
                .await?;
        if !sees {
            return Err(ApiError::NotFound("member not found"));
        }
    }
    state.store.join_thread(thread.id, user).await?;
    state.hub.publish(Event::ThreadMembersChanged {
        channel_id: thread.id,
        added: vec![user],
        removed: Vec::new(),
    });
    Ok(StatusCode::NO_CONTENT)
}

/// Leaves, or takes somebody out, for which one has to manage channels here.
async fn remove(
    Participant(ctx): Participant<WRITE>,
    Path((channel_id, user_id)): Path<(String, String)>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    let thread = thread(&state, ctx.user_id, &channel_id).await?;
    let user = UserId(parse_uuid(&user_id)?);
    if user != ctx.user_id && !thread.held.contains(Permissions::MANAGE_CHANNELS) {
        return Err(ApiError::Forbidden);
    }
    let members = state.store.thread_members(thread.id, thread.parent_message);
    if !members.await?.iter().any(|member| member.user_id == user) {
        return Err(ApiError::NotFound("member not found"));
    }
    state.store.leave_thread(thread.id, user).await?;
    state.hub.publish(Event::ThreadMembersChanged {
        channel_id: thread.id,
        added: Vec::new(),
        removed: vec![user],
    });
    Ok(StatusCode::NO_CONTENT)
}
