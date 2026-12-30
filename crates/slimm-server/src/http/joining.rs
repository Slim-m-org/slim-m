// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the others are told about an account, which for one that waits is nothing until it is in.

use std::collections::HashSet;
use std::sync::Arc;

use super::AppState;
use super::error::ApiError;
use crate::hub::{Event, moves_permissions, news_about};
use crate::ids::UserId;
use crate::permissions::Permissions;
use crate::store::SessionContext;

/// Tells everybody what happened to an account, once it is stored. Every event that
/// [`news_about`] knows somebody for goes this way and no other, which a test holds the sources to.
pub(super) async fn tell(state: &AppState, news: Event) {
    tell_all(state, vec![news]).await;
}

/// [`tell`] for several events, answering whom of them nobody was told about: while an account
/// waits, those who let people in hear that their list changed, and nobody hears who it was.
pub(super) async fn tell_all(state: &AppState, news: Vec<Event>) -> HashSet<UserId> {
    // Before the read below, or a right that was taken would still count during it.
    for event in &news {
        state.hub.outdate_answers(event);
    }
    let people: Vec<UserId> = news.iter().filter_map(news_about).collect();
    let waiting = match state.store.held_among(&people).await {
        Ok(waiting) => waiting,
        Err(err) => {
            tracing::warn!(error = %err, "could not tell who waits, so nobody was named");
            state.hub.publish(Event::JoinRequestsChanged);
            // A right that was taken still ends a running call at once, which goes by an event.
            if news.iter().any(moves_permissions) {
                state.hub.publish(Event::JoinGateChanged { user_id: None });
            }
            return HashSet::new();
        }
    };
    for event in news {
        if news_about(&event).is_none_or(|user| !waiting.contains(&user)) {
            state.hub.publish(event);
        }
    }
    if !waiting.is_empty() {
        state.hub.publish(Event::JoinRequestsChanged);
    }
    waiting
}

/// Somebody signed in for the first time, or came back after a kick or a ban.
pub(super) async fn arrived(state: &AppState, user: UserId) {
    let waiting = tell_all(state, vec![Event::MemberJoined(user)]).await;
    if waiting.is_empty() {
        crate::discord::import::claim_waiting(state, user, &[]).await;
    }
}

/// A new account exists. One that has to wait is greeted when it is let in.
pub(super) async fn registered(state: &AppState, user: UserId, is_held: bool) {
    tell(state, Event::MemberJoined(user)).await;
    if !is_held {
        super::welcome::post_welcome(state, user).await;
    }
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

/// `user` changed their profile, or somebody else did.
pub(crate) async fn profile_changed(state: &AppState, user: UserId) {
    tell(state, Event::ProfileChanged(user)).await;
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

/// Whether `caller` may learn of `user`, for a route with its own answer to an unknown id.
pub(super) async fn is_shown(
    state: &AppState,
    caller: UserId,
    user: UserId,
) -> anyhow::Result<bool> {
    Ok(hidden_from(state, caller, &[user]).await?.is_empty())
}

/// Refuses `user` the way an unknown id is refused, to whoever must not learn of them.
pub(super) async fn require_shown(
    state: &AppState,
    caller: UserId,
    user: UserId,
) -> Result<(), ApiError> {
    match is_shown(state, caller, user).await? {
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
    show_rows(state, user).await;
    let gate = Event::JoinGateChanged {
        user_id: Some(user),
    };
    tell_all(state, vec![gate, Event::MemberJoined(user)]).await;
    crate::discord::import::claim_waiting(state, user, &[]).await;
}

/// The channel and category rows on `user` were kept from bots until now. They hear of them before
/// they hear of the member, or the next list one sends back would take the rows away.
async fn show_rows(state: &AppState, user: UserId) {
    let rows = state.store.places_with_a_row_on(user).await;
    let rows = rows.unwrap_or_else(|err| {
        tracing::warn!(error = %err, "could not read which channels have a row on a new member");
        // One event about categories makes every bot look at all of its places again.
        vec![None]
    });
    for channel_id in rows.iter().flatten() {
        state.hub.publish(Event::OverwriteChanged {
            channel_id: *channel_id,
            previously_visible_to: Arc::default(),
        });
    }
    if rows.contains(&None) {
        state.hub.publish(Event::CategoryChanged);
    }
}
