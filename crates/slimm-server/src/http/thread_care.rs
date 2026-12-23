// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Locking a thread, and who is in it.
//!
//! Being in a thread means being told of its replies, as everybody is who wrote in it. It shows
//! nobody a thread they could not see already, but for a private one, which its members see. A locked thread takes no message but from those
//! who manage channels.

use std::sync::Arc;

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
use crate::store::ThreadMember;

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
    /// `None` for a private one.
    parent_message: Option<MessageId>,
    private_under: Option<ChannelId>,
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
    let channel = channel.ok_or(ApiError::Forbidden)?;
    let parent_message = channel.parent_message_id;
    if parent_message.is_none() && channel.private_under.is_none() {
        return Err(ApiError::BadRequest("the channel is not a thread"));
    }
    Ok(Thread {
        id,
        parent_message,
        private_under: channel.private_under,
        held,
    })
}

impl Thread {
    /// Whose viewers may be in it: seeing a thread of a message is seeing its channel.
    fn place(&self) -> ChannelId {
        self.private_under.unwrap_or(self.id)
    }

    async fn may_invite(&self, state: &AppState, caller: UserId) -> Result<bool, ApiError> {
        if self.held.contains(Permissions::MANAGE_CHANNELS) {
            return Ok(true);
        }
        let private = state.store.private_thread(self.id).await?;
        let open = private.is_none_or(|one| one.invitable || one.made_by == Some(caller));
        Ok(open && self.held.contains(Permissions::SEND_MESSAGES))
    }

    async fn has(&self, state: &AppState, user: UserId) -> Result<bool, ApiError> {
        Ok(match self.private_under {
            // Also one who does not see it now, or nobody could take them out for good.
            Some(_) => !state
                .store
                .threads_of_member(&[self.id], user)
                .await?
                .is_empty(),
            None => self
                .members(state)
                .await?
                .iter()
                .any(|one| one.user_id == user),
        })
    }

    async fn members(&self, state: &AppState) -> Result<Vec<ThreadMember>, ApiError> {
        Ok(match self.parent_message {
            Some(message) => state.store.thread_members(self.id, message).await?,
            None => state.store.private_thread_members(self.id).await?,
        })
    }

    /// Being a member of a private thread is what shows it, so somebody let in or taken out sees
    /// other channels now. `before` are those of them who saw it until then.
    fn announce(&self, state: &AppState, before: Vec<UserId>, change: Event) {
        if self.private_under.is_some() {
            state.hub.publish(Event::OverwriteChanged {
                channel_id: self.id,
                previously_visible_to: Arc::new(before),
            });
        }
        state.hub.publish(change);
    }
}

#[derive(Deserialize)]
struct LockRequest {
    locked: bool,
    /// Of a private one: whether everybody in it may bring in others.
    #[serde(default)]
    invitable: Option<bool>,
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
    let mut changed = state.store.set_thread_lock(thread.id, req.locked).await?;
    if let Some(invitable) = req.invitable {
        if thread.private_under.is_none() {
            return Err(ApiError::BadRequest("only a private thread has that"));
        }
        changed |= state
            .store
            .set_thread_invitable(thread.id, invitable)
            .await?;
    }
    if changed {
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
    let members = thread.members(&state).await?;
    let members = members.into_iter().map(|member| ThreadMemberDto {
        user_id: member.user_id.to_string(),
        joined_at: member.joined_at,
    });
    Ok(Json(members.collect()))
}

/// Joins, or brings in somebody else, who has to see the channel the thread belongs to.
async fn add(
    Participant(ctx): Participant<WRITE>,
    Path((channel_id, user_id)): Path<(String, String)>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    let thread = thread(&state, ctx.user_id, &channel_id).await?;
    let user = UserId(parse_uuid(&user_id)?);
    if user != ctx.user_id {
        if !thread.may_invite(&state, ctx.user_id).await? {
            return Err(ApiError::Forbidden);
        }
        let sees = state.store.is_member(user).await?
            && state
                .store
                .has_permission(user, thread.place(), Permissions::VIEW_CHANNEL)
                .await?;
        if !sees {
            return Err(ApiError::NotFound("member not found"));
        }
    }
    let before = state.store.viewers_among(thread.id, &[user]).await?;
    if !state.store.join_thread(thread.id, user).await? {
        return Ok(StatusCode::NO_CONTENT);
    }
    let change = Event::ThreadMembersChanged {
        channel_id: thread.id,
        added: vec![user],
        removed: Vec::new(),
    };
    thread.announce(&state, before, change);
    Ok(StatusCode::NO_CONTENT)
}

/// Leaves, or takes somebody out, for which one has to manage channels here. Asked again, as the
/// app does after a dropped connection, it answers the same.
async fn remove(
    Participant(ctx): Participant<WRITE>,
    Path((channel_id, user_id)): Path<(String, String)>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    let user = UserId(parse_uuid(&user_id)?);
    let thread = match thread(&state, ctx.user_id, &channel_id).await {
        // Whoever left a private one sees it no more, and learns only that they are out.
        Err(ApiError::Forbidden) if user == ctx.user_id => {
            let id = ChannelId(parse_uuid(&channel_id)?);
            return match state.store.has_left_thread(id, user).await? {
                true => Ok(StatusCode::NO_CONTENT),
                false => Err(ApiError::Forbidden),
            };
        }
        thread => thread?,
    };
    if user != ctx.user_id && !thread.held.contains(Permissions::MANAGE_CHANNELS) {
        return Err(ApiError::Forbidden);
    }
    if !thread.has(&state, user).await? {
        return match state.store.has_left_thread(thread.id, user).await? {
            true => Ok(StatusCode::NO_CONTENT),
            false => Err(ApiError::NotFound("member not found")),
        };
    }
    let before = state.store.viewers_among(thread.id, &[user]).await?;
    state.store.leave_thread(thread.id, user).await?;
    let change = Event::ThreadMembersChanged {
        channel_id: thread.id,
        added: Vec::new(),
        removed: vec![user],
    };
    thread.announce(&state, before, change);
    Ok(StatusCode::NO_CONTENT)
}
