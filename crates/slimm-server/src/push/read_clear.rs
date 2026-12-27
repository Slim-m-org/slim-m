// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Telling an account's other devices that a channel was read, so a phone that is not running
//! takes its delivered notifications down and corrects its badge.
//!
//! The envelope names the channel and nothing else: no sender, no text, no count.

use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde::Serialize;
use uuid::Uuid;

use crate::ids::{ChannelId, DeviceId, UserId};
use crate::store::{Store, now_ms};

use super::envelope::{DOMAIN, ENVELOPE_VERSION, PushKind};
use super::sealing::{TokenSlot, seal_to};
use super::{Enabled, dispatch};

/// How long reads of one channel by one device collapse into a single push.
pub(super) const DEFAULT_WINDOW: Duration = Duration::from_secs(3);

/// A read in flight, keyed by whose it is, where, and which device did the reading.
type Key = (UserId, ChannelId, DeviceId);

/// Whose channel a notification can sit under, whichever device did the reading.
type Pair = (UserId, ChannelId);

/// Past this many remembered pairs the memory is dropped, which only costs one extra push each.
const MAX_CLEARED: usize = 50_000;
/// A sleep writes them all, so it takes no more than a busy evening has.
const MAX_KEPT: usize = 2_000;

#[derive(Default)]
struct State {
    /// Reads collecting into a push, with whether a notification went out while they waited.
    pending: HashMap<Key, bool>,
    /// Pairs whose last read push went out, with no notification, lifecycle report or closed socket since.
    cleared: HashSet<Pair>,
}

/// Trailing coalescing: the first read opens a window, and the push goes out when it closes.
///
/// A pair already cleared sends nothing, since no device holds a notification or a badge to take down.
/// A restart forgets that, so an unknown pair still sends one read.
pub(super) struct ReadClearGate {
    pub(super) window: Duration,
    state: Mutex<State>,
}

impl ReadClearGate {
    pub(super) fn new(window: Duration) -> Self {
        Self {
            window,
            state: Mutex::new(State::default()),
        }
    }

    /// True when this read opened a window, false when one is already collecting it.
    pub(super) fn open(&self, key: Key) -> bool {
        self.lock().pending.insert(key, false).is_none()
    }

    /// Ends the window and answers whether the push should go out.
    ///
    /// Decided here and not when the read arrives: the notification a read answers is pushed by a
    /// task that may still be running then. A pair already cleared with nothing sent since has
    /// no notification on any device, so nothing goes.
    pub(super) fn close(&self, key: &Key) -> bool {
        let mut state = self.lock();
        let notified = state.pending.remove(key).unwrap_or(true);
        let pair = (key.0, key.1);
        if notified {
            return true;
        }
        if !state.cleared.insert(pair) {
            return false;
        }
        if state.cleared.len() > MAX_CLEARED {
            state.cleared.clear();
            state.cleared.insert(pair);
        }
        true
    }

    /// A notification is about to reach `user_id`'s devices under `channel_id`, so a read must clear it.
    pub(super) fn notified(&self, user_id: UserId, channel_id: ChannelId) {
        let mut state = self.lock();
        state.cleared.remove(&(user_id, channel_id));
        for (key, notified) in &mut state.pending {
            if key.0 == user_id && key.1 == channel_id {
                *notified = true;
            }
        }
    }

    /// Forgets what `user_id` has cleared: an open phone counts unread channels into its own badge,
    /// so a channel nobody was notified about may need clearing there again.
    pub(super) fn forget_user(&self, user_id: UserId) {
        self.lock().cleared.retain(|pair| pair.0 != user_id);
    }

    /// Some of the cleared pairs, for the server that starts after a sleep; the others send one
    /// read more.
    pub(super) fn kept(&self) -> Vec<(Uuid, Uuid)> {
        let state = self.lock();
        let cleared = state.cleared.iter().take(MAX_KEPT);
        cleared.map(|(user, channel)| (user.0, channel.0)).collect()
    }

    pub(super) fn put_back(&self, cleared: Vec<(Uuid, Uuid)>) {
        let cleared = cleared.into_iter();
        let pairs = cleared.map(|(user, channel)| (UserId(user), ChannelId(channel)));
        self.lock().cleared.extend(pairs);
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, State> {
        self.state
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }
}

#[derive(Serialize)]
struct ReadEnvelope {
    domain: &'static str,
    version: u8,
    kind: PushKind,
    channel_id: String,
    sent_at: i64,
}

/// Waits out the window, then sends a `read` for `channel_id` to every device of `user_id`
/// except `origin`, the one that did the reading.
pub(super) async fn deliver(
    enabled: Arc<Enabled>,
    gate: Arc<ReadClearGate>,
    store: Store,
    key: Key,
) {
    tokio::time::sleep(gate.window).await;
    if !gate.close(&key) {
        return;
    }
    let (user_id, channel_id, origin) = key;
    let targets = match store.push_targets(&[user_id]).await {
        Ok(targets) => targets,
        Err(err) => {
            tracing::warn!(error = %err, %channel_id, "push: failed to load a read's push targets");
            gate.notified(user_id, channel_id);
            return;
        }
    };
    let envelope = ReadEnvelope {
        domain: DOMAIN,
        version: ENVELOPE_VERSION,
        kind: PushKind::Read,
        channel_id: channel_id.to_string(),
        sent_at: now_ms(),
    };
    let Ok(plaintext) = serde_json::to_vec(&envelope) else {
        tracing::error!("push: read envelope failed to serialize");
        return;
    };
    let messages: Vec<_> = targets
        .iter()
        .filter(|target| target.device_id != origin)
        .filter_map(|target| seal_to(target, TokenSlot::Push, PushKind::Read, &plaintext))
        .collect();
    if messages.is_empty() {
        return;
    }
    let sent = dispatch::send_and_prune(&enabled, &store, &messages, "read").await;
    // A clear that never arrived leaves the notification up, so the next read must try again.
    if !sent.delivered.contains(&user_id) {
        gate.notified(user_id, channel_id);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key() -> Key {
        (
            UserId::generate(),
            ChannelId::generate(),
            DeviceId::generate(),
        )
    }

    #[test]
    fn a_pair_with_no_notification_since_its_last_read_sends_once() {
        let gate = ReadClearGate::new(Duration::ZERO);
        let first = key();
        assert!(gate.open(first));
        assert!(gate.close(&first), "an unknown pair sends one read");
        let again = (first.0, first.1, DeviceId::generate());
        assert!(gate.open(again));
        assert!(!gate.close(&again), "nothing was pushed since");
    }

    #[test]
    fn a_notification_in_the_window_or_after_it_makes_the_next_read_send() {
        let gate = ReadClearGate::new(Duration::ZERO);
        let first = key();
        gate.open(first);
        gate.notified(first.0, first.1);
        assert!(gate.close(&first), "pushed while the read waited");

        let second = (first.0, first.1, DeviceId::generate());
        gate.open(second);
        assert!(gate.close(&second));
        gate.notified(first.0, first.1);
        let third = (first.0, first.1, DeviceId::generate());
        gate.open(third);
        assert!(gate.close(&third), "pushed after the last clear");
    }

    #[test]
    fn forgetting_a_user_makes_only_their_next_read_send() {
        let gate = ReadClearGate::new(Duration::ZERO);
        let (theirs, other) = (key(), key());
        for key in [theirs, other] {
            gate.open(key);
            assert!(gate.close(&key));
        }
        gate.forget_user(theirs.0);
        gate.open(theirs);
        assert!(gate.close(&theirs));
        gate.open(other);
        assert!(!gate.close(&other));
    }
}
