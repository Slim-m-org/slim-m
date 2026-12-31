// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Holds deletes back when there are suddenly many of them, until an administrator looked.

use std::time::Duration;

use super::job::Job;
use crate::admin_alerts::{AlertKind, Notifier};
use crate::ids::MessageId;
use crate::state::AppState;
use crate::store::discord_link::{Admission, Link, Side};

const MOST: i64 = 300;
const WITHIN: Duration = Duration::from_secs(10 * 60);

fn subject(from: Side) -> &'static str {
    match from {
        Side::Discord => "from Discord",
        Side::Here => "to Discord",
    }
}

/// Whether a delete that `from` made may cross now. One that waits stays noted by the caller.
pub(super) async fn admit(job: &Job, from: Side, message: MessageId) -> anyhow::Result<bool> {
    let store = &job.state.store;
    let most = (MOST, WITHIN);
    let admission = store
        .admit_discord_delete((job.id, from), message, most)
        .await?;
    if admission == Admission::HeldNow {
        tell(&job.state, from).await;
    }
    Ok(admission == Admission::Goes)
}

async fn tell(state: &AppState, from: Side) {
    let detail = format!(
        "More than {MOST} messages were deleted within ten minutes, so deletes {} are paused until you allow them.",
        subject(from)
    );
    Notifier::from_state(state)
        .raise(AlertKind::DiscordLink, subject(from), &detail)
        .await;
}

/// The process can die between the hold and the word about it. Said twice it is heard once.
pub(super) async fn tell_again(state: &AppState, link: &Link) {
    for (is_held, from) in [(link.held_in, Side::Discord), (link.held_out, Side::Here)] {
        if is_held {
            tell(state, from).await;
        }
    }
}

/// Lets go everything that waits at this moment, however much it is. What is deleted after that
/// counts from the beginning again.
pub(super) async fn release(
    state: &AppState,
    (link, job): (uuid::Uuid, Option<&Job>),
    from: Side,
) -> anyhow::Result<()> {
    state.store.free_discord_link_deletes(link, from).await?;
    looked_at(state, from).await;
    if let Some(job) = job {
        job.noted.notify_one();
        job.news_here.notify_one();
    }
    Ok(())
}

/// Somebody decided what becomes of what was held.
pub(super) async fn looked_at(state: &AppState, from: Side) {
    Notifier::from_state(state)
        .resolve(AlertKind::DiscordLink, subject(from))
        .await;
}

/// The link is about to end, and nothing goes to Discord after that. What was deleted here and
/// did not get there stays, so whoever runs the Space hears of it.
pub(super) async fn tell_what_stays_there(state: &AppState) -> anyhow::Result<()> {
    let (_, deletes) = state.store.undone_discord_deletes().await?;
    let strays = state.store.strays_on_discord().await?;
    if (deletes, strays) == (0, 0) {
        return Ok(());
    }
    looked_at(state, Side::Here).await;
    let mut detail = String::new();
    if deletes > 0 {
        detail += &format!(
            "Messages that were deleted here and are still on Discord, because Discord sync stopped before they were deleted there: {deletes}. "
        );
    }
    if strays > 0 {
        detail += &format!(
            "Messages where Discord sync could not remove a copy that was misplaced or has since been cut: {strays}. "
        );
    }
    detail += "They can only be deleted there now.";
    Notifier::from_state(state)
        .raise(AlertKind::DiscordLink, "left on Discord", &detail)
        .await;
    Ok(())
}
