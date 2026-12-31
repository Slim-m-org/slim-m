// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Tells others what changes about a connected person with no event of its own: they go idle, they
//! come back, they turn to another Space or to this one.

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use tokio::sync::Notify;

use crate::hub::{Event, Hub};
use crate::ids::UserId;
use crate::presence::Visibility;
use crate::sleep::work;
use crate::store::Store;

/// Runs for one connection's whole lifetime and ends with it.
pub(super) struct StandingWatch {
    task: tokio::task::AbortHandle,
    is_told_idle: Arc<AtomicBool>,
    news: Arc<News>,
}

#[derive(Default)]
struct News {
    came_back: Notify,
    switched: Notify,
}

impl StandingWatch {
    /// `is_told_idle` is what others hold this person for by now.
    pub(super) fn begin(hub: Hub, store: Store, user_id: UserId, is_told_idle: bool) -> Self {
        let is_told_idle = Arc::new(AtomicBool::new(is_told_idle));
        let news = Arc::new(News::default());
        let watch = watch(hub, store, user_id, (is_told_idle.clone(), news.clone()));
        Self {
            task: crate::blocking::detached(watch).abort_handle(),
            is_told_idle,
            news,
        }
    }

    pub(super) fn is_told_idle(&self) -> bool {
        self.is_told_idle.load(Ordering::Acquire)
    }

    /// The person is at the device again: others need not wait for the next poll.
    pub(super) fn came_back(&self) {
        self.news.came_back.notify_one();
    }

    /// Their screen turned to another Space or to this one, which is told once it has settled.
    pub(super) fn switched(&self) {
        self.news.switched.notify_one();
    }
}

impl Drop for StandingWatch {
    fn drop(&mut self) {
        self.task.abort();
    }
}

/// Idle is purely a function of elapsed time against `PresenceTracker`'s
/// clock, not an event anything publishes on its own, so nothing would ever
/// tell a live viewer it happened otherwise: a connection that goes quiet
/// would read as online forever to everyone already watching, until some
/// unrelated event happened to touch this user's row again.
///
/// A user with several live connections runs one of these per connection,
/// all polling the one shared idle clock those connections share; a
/// transition can be published more than once for the same instant, which
/// costs one `presence_visibility` lookup plus a re-derivation per receiving
/// connection, the same trade `Hub::publish`'s own callers accept elsewhere.
///
/// **Published only for [`Visibility::Online`], and that is a privacy
/// property rather than an optimisation.** [`crate::presence::status_for`]
/// ignores `idle` entirely for the other three, so a frame here would carry no
/// information any viewer is allowed to act on - but it would still be a
/// frame, arriving exactly when a user who chose to appear offline went quiet
/// and again when they came back. An observer timestamping frames learns
/// their activity pattern from that alone, however correct the derived status
/// is. Connects and disconnects are withheld for the same reason, in
/// `super::signals::change_status`.
async fn watch(
    hub: Hub,
    store: Store,
    user_id: UserId,
    (is_told_idle, news): (Arc<AtomicBool>, Arc<News>),
) {
    // Whoever is not back yet after a sleep would miss it.
    work::sockets_back().await;
    let mut ticks = tokio::time::interval(hub.idle_poll_interval());
    ticks.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    let settled = tokio::time::sleep(Duration::ZERO);
    tokio::pin!(settled);
    let mut is_settling = false;
    loop {
        tokio::select! {
            _ = ticks.tick() => {}
            () = news.came_back.notified() => {}
            () = news.switched.notified() => {
                settled.as_mut().reset(tokio::time::Instant::now() + hub.screen_settle());
                is_settling = true;
                continue;
            }
            () = &mut settled, if is_settling => is_settling = false,
        }
        let now_idle = hub.presence().is_idle(user_id);
        let was_told = is_told_idle.swap(now_idle, Ordering::AcqRel);
        // What else is told meanwhile does not wait for the switch, nor hurry it.
        let has_switched = !is_settling && hub.presence().settle_screens(user_id);
        if was_told == now_idle && !has_switched {
            continue;
        }
        // Read per transition, not once: visibility can change mid-connection.
        if matches!(
            store.presence_visibility(user_id).await,
            Ok(Some(Visibility::Online))
        ) {
            hub.publish(Event::presence_changed(user_id));
        }
    }
}
