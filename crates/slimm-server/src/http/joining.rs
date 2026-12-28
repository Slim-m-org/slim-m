// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the others are told when an account comes in, which for one that waits is only then.

use super::AppState;
use crate::hub::Event;
use crate::ids::UserId;
use crate::store::SessionContext;

/// Somebody signed in for the first time, or came back after a kick or a ban.
pub(super) async fn arrived(state: &AppState, user: UserId) -> anyhow::Result<()> {
    if state.store.is_held(user).await? {
        state.hub.publish(Event::JoinRequestsChanged);
        return Ok(());
    }
    state.hub.publish(Event::MemberJoined(user));
    crate::discord::import::claim_waiting(state, user).await;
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

/// `ctx` linked an account, which ends the step that asked for one when it is known here.
pub(super) async fn linked(state: &AppState, ctx: &SessionContext) -> anyhow::Result<()> {
    if !ctx.held {
        return Ok(());
    }
    match state.store.settle_link_step(ctx.user_id).await? {
        Some(true) => let_in(state, &[ctx.user_id]).await,
        _ => state.hub.publish(Event::JoinRequestsChanged),
    }
    Ok(())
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
    }
}

async fn announce(state: &AppState, user: UserId) {
    state.hub.publish(Event::JoinGateChanged {
        user_id: Some(user),
    });
    state.hub.publish(Event::MemberJoined(user));
    crate::discord::import::claim_waiting(state, user).await;
}
