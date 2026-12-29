// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Locking a thread, and who is in it.
//!
//! Being in a thread means being told of its replies, as everybody is who wrote in it. It shows
//! nobody a thread they could not see already, but for a private one, which its members see. A
//! locked thread takes no message but from those who manage channels.

use std::sync::Arc;

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::routing::{get, put};
use serde::{Deserialize, Serialize};

use super::AppState;
use super::discord_rights::may_manage_thread;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json, WRITE};
use super::messages::parse_uuid;
use super::new_account::{self, Act};
use super::participant::Participant;
use super::private_threads::too_many;
use super::space_owner::{turn_for, turn_to_judge};
use crate::hub::Event;
use crate::ids::{ChannelId, MessageId, UserId};
use crate::permissions::Permissions;
use crate::store::{Channel, Joined, ThreadMember, ThreadPatch};

const BODY_LIMIT: usize = 1024;

const FULL: &str = "the thread has too many members";

pub fn routes() -> Router<AppState> {
    Router::new()
        .route(
            "/channels/{channel_id}/thread-lock",
            get(standing).merge(put(lock)),
        )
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
    thread_at(state, caller, ChannelId(parse_uuid(raw)?)).await
}

async fn thread_at(state: &AppState, caller: UserId, id: ChannelId) -> Result<Thread, ApiError> {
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

    /// Whether somebody who asked for nothing may be let in.
    async fn may_take(&self, state: &AppState, user: UserId) -> Result<bool, ApiError> {
        let store = &state.store;
        let sees = store.has_permission(user, self.place(), Permissions::VIEW_CHANNEL);
        Ok(store.is_member(user).await? && sees.await?)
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
        let sight = self.private_under.map(|_| Event::OverwriteChanged {
            channel_id: self.id,
            previously_visible_to: Arc::new(before),
        });
        // Whoever is taken out has to hear of it while they still know the thread.
        let is_taken =
            matches!(&change, Event::ThreadMembersChanged { removed, .. } if !removed.is_empty());
        let (first, then) = match is_taken {
            true => (Some(change), sight),
            false => (sight, Some(change)),
        };
        for event in first.into_iter().chain(then) {
            state.hub.publish(event);
        }
    }
}

#[derive(Serialize)]
struct LockDto {
    locked: bool,
    /// `null` for a thread that is not private.
    invitable: Option<bool>,
    /// Whether the caller may bring in others.
    may_invite: bool,
}

async fn standing(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
) -> Result<Json<LockDto>, ApiError> {
    let thread = thread(&state, ctx.user_id, &channel_id).await?;
    let private = state.store.private_thread(thread.id).await?;
    Ok(Json(LockDto {
        locked: state.store.thread_is_locked(thread.id).await?,
        invitable: private.map(|one| one.invitable),
        may_invite: thread.may_invite(&state, ctx.user_id).await?,
    }))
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
    parts: Parts,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
    Json(req): Json<LockRequest>,
) -> Result<StatusCode, ApiError> {
    let channel = ChannelId(parse_uuid(&channel_id)?);
    may_lock(&state, &parts, ctx.user_id, channel, &req).await?;
    let patch = ThreadPatch {
        locked: Some(req.locked),
        invitable: req.invitable,
        ..ThreadPatch::default()
    };
    let (judge, turn) = turn_for(&state, &ctx).await?;
    may_lock(&judge, &parts, ctx.user_id, channel, &req).await?;
    let stored = judge.store.edit_thread(turn, channel, patch).await?;
    if stored.map_err(too_many)? {
        state.hub.publish(Event::ThreadChanged {
            channel_id: channel,
        });
    }
    Ok(StatusCode::NO_CONTENT)
}

async fn may_lock(
    state: &AppState,
    parts: &Parts,
    caller: UserId,
    channel: ChannelId,
    req: &LockRequest,
) -> Result<(), ApiError> {
    let thread = thread_at(state, caller, channel).await?;
    if !may_manage_thread(state, parts, (caller, thread.held), channel).await? {
        return Err(ApiError::Forbidden);
    }
    match req.invitable.is_some() && thread.private_under.is_none() {
        true => Err(ApiError::BadRequest("only a private thread has that")),
        false => Ok(()),
    }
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
    let channel = ChannelId(parse_uuid(&channel_id)?);
    let user = UserId(parse_uuid(&user_id)?);
    if may_let_in(&state, ctx.user_id, channel, user)
        .await?
        .private_under
        .is_some()
    {
        new_account::ask(&state, ctx.user_id, Act::Reach(&[user])).await?;
    }
    let (judge, turn) = turn_for(&state, &ctx).await?;
    let thread = may_let_in(&judge, ctx.user_id, channel, user).await?;
    let before = judge.store.viewers_among(channel, &[user]).await?;
    match judge.store.join_thread(turn, channel, user).await? {
        Joined::New => {}
        Joined::Already => return Ok(StatusCode::NO_CONTENT),
        Joined::Full => return Err(ApiError::Conflict(FULL)),
        Joined::Gone => return Err(ApiError::NotFound("member not found")),
    }
    let change = Event::ThreadMembersChanged {
        channel_id: thread.id,
        added: vec![user],
        removed: Vec::new(),
    };
    thread.announce(&state, before, change);
    Ok(StatusCode::NO_CONTENT)
}

/// The thread, if `caller` may join it or let `user` in.
async fn may_let_in(
    state: &AppState,
    caller: UserId,
    channel: ChannelId,
    user: UserId,
) -> Result<Thread, ApiError> {
    let thread = thread_at(state, caller, channel).await?;
    if user != caller {
        if !thread.may_invite(state, caller).await? {
            return Err(ApiError::Forbidden);
        }
        if !thread.may_take(state, user).await? {
            return Err(ApiError::NotFound("member not found"));
        }
    }
    Ok(thread)
}

/// How many people one message lets into a private thread.
const MAX_BROUGHT_IN: usize = 25;

/// Lets those whom a message of `caller`'s mentions into the private thread it is in, as far as
/// `caller` could have let them in one by one. The message is stored, so a failure is only logged.
#[doc(hidden)]
pub async fn bring_in(state: &AppState, caller: UserId, channel: ChannelId, people: &[UserId]) {
    let brought = try_bring_in(state, caller, channel, people).await;
    if brought.is_err() {
        tracing::warn!("message stored, but letting in whom it mentions failed");
    }
}

async fn try_bring_in(
    state: &AppState,
    caller: UserId,
    channel: ChannelId,
    people: &[UserId],
) -> Result<(), ApiError> {
    // Most messages mention only those who are in it already, and must not queue to write for that.
    let Some((_, people)) = whom_to_bring_in(state, caller, channel, people).await? else {
        return Ok(());
    };
    let (judge, turn) = turn_to_judge(state).await?;
    let Some((thread, people)) = whom_to_bring_in(&judge, caller, channel, &people).await? else {
        return Ok(());
    };
    let before = judge.store.viewers_among(channel, &people).await?;
    let added = judge.store.join_thread_together(turn, channel, &people);
    let added = added.await?;
    if !added.is_empty() {
        let change = Event::ThreadMembersChanged {
            channel_id: thread.id,
            added,
            removed: Vec::new(),
        };
        thread.announce(state, before, change);
    }
    Ok(())
}

/// Those of `people` who are not in the private thread at `channel` and whom `caller` may let
/// in; `None` if that is nobody. However many they are, they cost the same few reads.
async fn whom_to_bring_in(
    state: &AppState,
    caller: UserId,
    channel: ChannelId,
    people: &[UserId],
) -> Result<Option<(Thread, Vec<UserId>)>, ApiError> {
    if people.is_empty() {
        return Ok(None);
    }
    let Some(thread) = private_to_bring_into(state, caller, channel).await? else {
        return Ok(None);
    };
    let inside = state.store.in_thread_among(channel, people).await?;
    let outside = people.iter().filter(|user| !inside.contains(user));
    let outside: Vec<UserId> = outside.take(MAX_BROUGHT_IN).copied().collect();
    if outside.is_empty() {
        return Ok(None);
    }
    let members = state.store.members_among(&outside).await?;
    let mut allowed = state.store.viewers_among(thread.place(), &outside).await?;
    allowed.retain(|user| members.contains(user));
    Ok((!allowed.is_empty()).then_some((thread, allowed)))
}

/// The private thread at `channel`, if there is one that `caller` may bring others into.
async fn private_to_bring_into(
    state: &AppState,
    caller: UserId,
    channel: ChannelId,
) -> Result<Option<Thread>, ApiError> {
    let is_private = |one: Channel| one.private_under.is_some();
    if !state.store.channel(channel).await?.is_some_and(is_private) {
        return Ok(None);
    }
    let thread = thread_at(state, caller, channel).await?;
    let may_invite = thread.may_invite(state, caller).await?;
    Ok(may_invite.then_some(thread))
}

/// Leaves, or takes somebody out, for which one has to manage the thread. Asked again, as the
/// app does after a dropped connection, it answers the same.
async fn remove(
    Participant(ctx): Participant<WRITE>,
    parts: Parts,
    Path((channel_id, user_id)): Path<(String, String)>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    let channel = ChannelId(parse_uuid(&channel_id)?);
    let user = UserId(parse_uuid(&user_id)?);
    let who = (ctx.user_id, user);
    if may_take_out(&state, &parts, who, channel).await?.is_none() {
        return Ok(StatusCode::NO_CONTENT);
    }
    let (judge, turn) = turn_for(&state, &ctx).await?;
    let Some(thread) = may_take_out(&judge, &parts, who, channel).await? else {
        return Ok(StatusCode::NO_CONTENT);
    };
    let before = judge.store.viewers_among(channel, &[user]).await?;
    judge.store.leave_thread(turn, channel, user).await?;
    let change = Event::ThreadMembersChanged {
        channel_id: thread.id,
        added: Vec::new(),
        removed: vec![user],
    };
    thread.announce(&state, before, change);
    Ok(StatusCode::NO_CONTENT)
}

/// The thread, if `caller` may take `user` out of it; `None` when they are out already.
async fn may_take_out(
    state: &AppState,
    parts: &Parts,
    (caller, user): (UserId, UserId),
    channel: ChannelId,
) -> Result<Option<Thread>, ApiError> {
    let thread = match thread_at(state, caller, channel).await {
        // Whoever left a private one sees it no more, and learns only that they are out.
        Err(ApiError::Forbidden) if user == caller => {
            return match state.store.has_left_thread(channel, user).await? {
                true => Ok(None),
                false => Err(ApiError::Forbidden),
            };
        }
        thread => thread?,
    };
    let who = (caller, thread.held);
    if user != caller && !may_manage_thread(state, parts, who, channel).await? {
        return Err(ApiError::Forbidden);
    }
    if thread.has(state, user).await? {
        return Ok(Some(thread));
    }
    match state.store.has_left_thread(channel, user).await? {
        true => Ok(None),
        false => Err(ApiError::NotFound("member not found")),
    }
}
