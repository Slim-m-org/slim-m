// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Telling opted-in members that a call started, grew or went live (decision 0107).
//!
//! Detached from the webhook delivery: LiveKit retries anything slow, and a notice that fails
//! must not turn a join into a retry.

use std::collections::HashSet;

use super::super::AppState;
use crate::hub::Event;
use crate::ids::{ChannelId, UserId};
use crate::push::VoiceNotice;
use crate::store::now_ms;
use crate::voice_notify::{self, Activity};

/// The join that opens a call, or one into a call already under way.
pub(super) fn join_activity(present_before: &[UserId], joiner: UserId) -> Activity {
    if present_before.iter().all(|user| *user == joiner) {
        Activity::CallStarted
    } else {
        Activity::Joined
    }
}

/// [`announce`] for a join, with the activity read against only the people the call roster shows: a hidden member already there must not turn the first visible join into a plain one.
pub(super) fn announce_join(
    state: &AppState,
    channel_id: ChannelId,
    joiner: UserId,
    present_before: Vec<UserId>,
) {
    let present = state.voice.live_state().present(channel_id);
    let state = state.clone();
    crate::sleep::work::spawn("pushes", async move {
        let result = async {
            let visible = visible_among(&state, &present_before).await?;
            let activity = join_activity(&visible, joiner);
            run(&state, channel_id, joiner, activity, &present).await
        };
        if let Err(err) = result.await {
            tracing::warn!(%err, %channel_id, "could not announce voice activity");
        }
    });
}

async fn visible_among(state: &AppState, users: &[UserId]) -> anyhow::Result<Vec<UserId>> {
    let visibility = state.store.presence_visibility_many(users).await?;
    Ok(users
        .iter()
        .copied()
        .filter(|user| visibility.get(user) != Some(&crate::presence::Visibility::Hidden))
        .collect())
}

/// Works out who to tell and tells them, off the caller's task.
pub(super) fn announce(state: &AppState, channel_id: ChannelId, actor: UserId, activity: Activity) {
    let present = state.voice.live_state().present(channel_id);
    let state = state.clone();
    crate::sleep::work::spawn("pushes", async move {
        if let Err(err) = run(&state, channel_id, actor, activity, &present).await {
            tracing::warn!(%err, %channel_id, "could not announce voice activity");
        }
    });
}

async fn run(
    state: &AppState,
    channel_id: ChannelId,
    actor: UserId,
    activity: Activity,
    present: &[UserId],
) -> anyhow::Result<()> {
    let now_ms = now_ms();
    let audience = voice_notify::audience(
        &state.store,
        &voice_notify::Event {
            channel_id,
            actor,
            activity,
            present,
            now_ms,
        },
    )
    .await?;
    if audience.is_empty() {
        return Ok(());
    }

    let reachable = reachable(state, &audience).await?;
    let windows = state.voice.notice_windows();
    let claimed: Vec<(UserId, i64)> = audience
        .into_iter()
        .filter(|user| reachable.contains(user))
        .filter_map(|user| {
            windows
                .claim(channel_id, user, now_ms)
                .map(|stamp| (user, stamp))
        })
        .collect();
    if claimed.is_empty() {
        return Ok(());
    }
    let told: Vec<UserId> = claimed.iter().map(|(user, _)| *user).collect();
    for user_id in &told {
        state.hub.publish(Event::VoiceNotice {
            user_id: *user_id,
            channel_id,
            actor_id: actor,
            activity,
        });
    }
    let delivered = state
        .push
        .notify_voice_activity(
            state.store.clone(),
            VoiceNotice {
                channel_id,
                actor_id: actor,
                activity,
                recipients: told,
            },
        )
        .await;
    let presence = state.hub.presence();
    for (user, stamp) in claimed {
        if !delivered.contains(&user) && !presence.is_connected(user) {
            windows.release(channel_id, user, stamp);
        }
    }
    Ok(())
}

/// Who a notice could reach at all: connected now, or holding a push device the relay serves.
/// A window is only spent on someone it can reach.
async fn reachable(state: &AppState, audience: &[UserId]) -> anyhow::Result<HashSet<UserId>> {
    let presence = state.hub.presence();
    let mut reachable: HashSet<UserId> = audience
        .iter()
        .copied()
        .filter(|user| presence.is_connected(*user))
        .collect();
    if state.push.is_enabled() {
        let wanted: HashSet<UserId> = audience.iter().copied().collect();
        reachable.extend(
            state
                .store
                .users_with_push_devices()
                .await?
                .into_iter()
                .filter(|user| wanted.contains(user)),
        );
    }
    Ok(reachable)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_join_into_an_empty_call_starts_it() {
        let joiner = UserId::generate();
        assert_eq!(join_activity(&[], joiner), Activity::CallStarted);
        assert_eq!(join_activity(&[joiner], joiner), Activity::CallStarted);
    }

    #[test]
    fn a_join_beside_someone_else_is_just_a_join() {
        assert_eq!(
            join_activity(&[UserId::generate()], UserId::generate()),
            Activity::Joined
        );
    }
}
