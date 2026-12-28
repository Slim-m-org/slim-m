// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the others are told when an account comes in, which for one that waits is only then.

use std::collections::HashSet;

use super::AppState;
use super::error::ApiError;
use crate::hub::Event;
use crate::ids::UserId;
use crate::permissions::Permissions;
use crate::store::SessionContext;

/// Somebody signed in for the first time, or came back after a kick or a ban.
pub(super) async fn arrived(state: &AppState, user: UserId) -> anyhow::Result<()> {
    if state.store.is_held(user).await? {
        state.hub.publish(Event::JoinRequestsChanged);
        return Ok(());
    }
    state.hub.publish(Event::MemberJoined(user));
    crate::discord::import::claim_waiting(state, user, &[]).await;
    Ok(())
}

/// A new account exists. One that has to wait is announced to those who let people in.
pub(super) async fn registered(state: &AppState, user: UserId, is_held: bool) {
    if is_held {
        state.hub.publish(Event::JoinRequestsChanged);
        return;
    }
    state.hub.publish(Event::MemberJoined(user));
    super::welcome::post_welcome(state, user).await;
}

/// `ctx` linked or unlinked an account, which may end the step that asks for one or open it again.
pub(super) async fn links_changed(state: &AppState, ctx: &SessionContext) -> anyhow::Result<()> {
    if !ctx.held {
        return Ok(());
    }
    match state.store.settle_link_step(ctx.user_id).await? {
        Some(true) => let_in(state, &[ctx.user_id]).await,
        _ => state.hub.publish(Event::JoinRequestsChanged),
    }
    Ok(())
}

/// `user` changed their profile, or somebody else did. While they wait only those who let people
/// in are told, and not who it was.
pub(super) async fn profile_changed(state: &AppState, user: UserId) {
    match state.store.is_held(user).await {
        Ok(false) => state.hub.publish(Event::ProfileChanged(user)),
        Ok(true) => state.hub.publish(Event::JoinRequestsChanged),
        Err(err) => tracing::warn!(error = %err, "could not announce a changed profile"),
    }
}

/// Those of `people` whom `caller` must not learn of: somebody who waits is shown to nobody but
/// themselves and those who let people in.
pub(super) async fn hidden_from(
    state: &AppState,
    caller: UserId,
    people: &[UserId],
) -> anyhow::Result<HashSet<UserId>> {
    let mut waiting = state.store.held_among(people).await?;
    waiting.remove(&caller);
    if !waiting.is_empty() {
        let rights = state.store.base_permissions(caller).await?;
        if rights.contains(Permissions::KICK_MEMBERS) {
            waiting.clear();
        }
    }
    Ok(waiting)
}

/// Refuses `user` the way an unknown id is refused, to whoever must not learn of them.
pub(super) async fn require_shown(
    state: &AppState,
    caller: UserId,
    user: UserId,
) -> Result<(), ApiError> {
    match hidden_from(state, caller, &[user]).await?.is_empty() {
        true => Ok(()),
        false => Err(ApiError::NotFound("user not found")),
    }
}

/// `users` wait for nothing but the rules any more: they are members to everybody, are greeted,
/// and get what a link of theirs proved in the meantime.
pub(super) async fn let_in(state: &AppState, users: &[UserId]) {
    for user in users {
        announce(state, *user).await;
        super::welcome::post_welcome(state, *user).await;
    }
    state.hub.publish(Event::JoinRequestsChanged);
}

/// [`let_in`] for everybody a setting let in at once, without a greeting for each.
pub(super) async fn let_in_together(state: &AppState, users: &[UserId]) {
    for user in users {
        announce(state, *user).await;
    }
    if !users.is_empty() {
        state.hub.publish(Event::JoinRequestsChanged);
        crate::join_notice::tell_let_in(state, users.to_vec()).await;
    }
}

async fn announce(state: &AppState, user: UserId) {
    state.hub.publish(Event::JoinGateChanged {
        user_id: Some(user),
    });
    state.hub.publish(Event::MemberJoined(user));
    crate::discord::import::claim_waiting(state, user, &[]).await;
}
