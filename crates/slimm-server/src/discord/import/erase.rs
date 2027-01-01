// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! People from Discord who come here themselves, and those who want nothing of theirs here.

use std::sync::Arc;
use std::time::Duration;

use super::claimed_picture;
use crate::forward_events::publish_detached;
use crate::http::profile_changed;
use crate::hub::{Event, Renumbered};
use crate::ids::UserId;
use crate::message_removed::RemovedMessages;
use crate::state::AppState;
use crate::store::Turn;
use crate::store::discord_import::Claim;
use slimm_discord::ids::Snowflake;

const BETWEEN_BLOCKS: Duration = Duration::from_millis(200);

/// A member linked their Discord account: what was copied from them is theirs now.
/// The names of roles an admin has to give are returned.
pub async fn claimed(
    state: &AppState,
    member: UserId,
    external_id: &str,
) -> anyhow::Result<Vec<String>> {
    let Some(id) = Snowflake::parse(external_id) else {
        return Ok(Vec::new());
    };
    let Some(claim) = state.store.claim_discord_person(member, id).await? else {
        link_changed(state).await?;
        return Ok(Vec::new());
    };
    Ok(announce_claim(state, member, claim).await)
}

/// Has open apps ask again whom the mentions in copied messages mean, after a link came or went
/// that moved no message.
pub(crate) async fn link_changed(state: &AppState) -> anyhow::Result<()> {
    if state.store.keeps_copied_texts().await? {
        state.hub.imported_people_changed();
    }
    Ok(())
}

/// Claims what a refusal left waiting, now that `user` and a ban on `people` are no longer in the
/// way. A failure is
/// only logged: what was asked for is done, and linking again claims as well.
pub(crate) async fn claim_waiting(state: &AppState, user: UserId, people: &[i64]) {
    match state.store.claim_waiting(user, people).await {
        Ok(claims) => {
            for (member, claim) in claims {
                announce_claim(state, member, claim).await;
            }
        }
        Err(err) => tracing::error!(error = %err, %user, "a copied account was not claimed"),
    }
}

/// Tells everybody that `member` is somebody from Discord now, and moves their messages.
pub(crate) async fn announce_claim(state: &AppState, member: UserId, claim: Claim) -> Vec<String> {
    for role_id in claim.roles.iter().chain(&claim.sees_more) {
        state.hub.publish(Event::RoleChanged {
            role_id: *role_id,
            change: None,
        });
    }
    if let Err(err) = claimed_picture::hand_over(state, Some(member)).await {
        tracing::warn!(error = %err, %member, "the picture of a claimed account did not come along");
    }
    profile_changed(state, member).await;
    if claim.renumbered {
        state.discord_renumbered(Renumbered::Person);
    }
    let background = state.clone();
    crate::sleep::work::spawn("discord_import", async move {
        let moved = background.store.move_claimed_messages().await;
        // Whoever wrote nothing is mentioned all the same.
        background.hub.imported_people_changed();
        if let Err(err) = moved {
            tracing::error!(error = %err, "copied messages were not all moved to who claimed them; the next start goes on");
        }
    });
    claim.held_back.into_iter().map(|(_, name)| name).collect()
}

/// Moves what claimed accounts wrote, and tells open apps to read it again once that is done.
async fn move_claimed(state: &AppState) -> anyhow::Result<()> {
    let moved = state.store.move_claimed_messages().await;
    // A move that failed part way has moved some of them already.
    if !matches!(moved, Ok(0)) {
        state.hub.imported_people_changed();
    }
    moved.map(drop)
}

/// Removes an imported person with everything they wrote, for good. False when the account
/// is not one. The words go in the background; a restart goes on with it.
pub async fn erase(state: &AppState, user: UserId) -> anyhow::Result<bool> {
    state.store.discord_key().await?;
    let turn = state.store.turn().await?;
    erase_in(state, turn, user).await
}

/// [`erase`] for somebody who was judged in `turn`.
pub(crate) async fn erase_in(state: &AppState, turn: Turn, user: UserId) -> anyhow::Result<bool> {
    let judge = turn.store().clone();
    if !judge.block_imported_person(turn, user).await? {
        return Ok(false);
    }
    let state = state.clone();
    crate::sleep::work::spawn("discord_import", async move {
        if let Err(err) = sweep(&state).await {
            tracing::error!(error = %err, "an imported person was not removed whole; the next start goes on");
        }
    });
    Ok(true)
}

/// Takes the number and the name of somebody who was removed out of what others wrote.
async fn forget_mentions(state: &AppState, user: UserId) -> anyhow::Result<()> {
    let store = &state.store;
    let erased = store.erased_person(user).await?;
    let mut after = None;
    while let Some((last, edited)) = store.forget_mentions(&erased, after).await? {
        after = Some(last);
        state.hub.wait_for_publish_headroom().await;
        publish_detached(store, &state.hub, &edited).await;
        tokio::time::sleep(BETWEEN_BLOCKS).await;
    }
    for id in store.forget_in_channels(&erased).await? {
        state.hub.wait_for_publish_headroom().await;
        let _in_order = state.hub.channel_news().await;
        if let Some(channel) = store.channel(id).await? {
            let restricted = store.channel_restricted(id).await?;
            let news = Event::ChannelUpdated(Arc::new(channel), restricted);
            state.hub.publish(news);
        }
    }
    Ok(())
}

/// Finishes every claim and every removal, whatever interrupted them. A running copy that had
/// not heard of one yet may have added to it, so this runs at the end of each copy as well.
pub async fn sweep(state: &AppState) -> anyhow::Result<()> {
    let store = &state.store;
    move_claimed(state).await?;
    for user in store.blocked_imported_accounts().await? {
        loop {
            let some = store.some_messages_of(user).await?;
            if some.is_empty() {
                break;
            }
            // Everybody connected hears of each one, and a line that is flooded is cut.
            tokio::time::sleep(BETWEEN_BLOCKS).await;
            for (channel_id, message_id) in some {
                // Forwards of their words by others go along, as with any deleted message.
                state.hub.wait_for_publish_headroom().await;
                let gone = store.erase_discord_message(channel_id, message_id).await?;
                RemovedMessages::one((channel_id, message_id), gone)
                    .announce(store, &state.hub, &state.media)
                    .await;
            }
        }
        store.empty_deleted_messages_of(user).await?;
        forget_mentions(state, user).await?;
        match store.delete_account(user).await {
            Ok(_) => {
                let _guard = state.media.profile_guard().await;
                state.media.delete_avatar(&user.to_string()).await?;
                profile_changed(state, user).await;
            }
            Err(err) => {
                tracing::error!(error = ?err, "an imported account could not be removed; the next start tries again")
            }
        }
    }
    store.count_copied_emoji().await?;
    store.forget_blocked_owners().await
}

/// After a copy ended, however it did. The next start does it again, so a failure is only told.
pub(super) async fn forget_owners(state: &AppState) {
    if let Err(err) = state.store.forget_blocked_owners().await {
        tracing::error!(error = %err, "who allowed a Discord copy was not forgotten; the next start tries again");
    }
}
