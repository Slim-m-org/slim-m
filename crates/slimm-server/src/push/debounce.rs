// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Collapsing a burst of messages into one wake per device.
//!
//! Split out of [`super`] because it is a self-contained decision with its own
//! invariant - a window may only stay shut when the device was really woken -
//! and because that invariant is worth testing without a store, a relay, or an
//! HTTP stack anywhere near it. [`super::deliver::deliver`] is the only caller.

use std::collections::HashMap;
use std::sync::Mutex;

use tokio::sync::watch;

use crate::ids::{ChannelId, DeviceId, MessageId};
use crate::store::now_ms;

/// Collapses a burst of triggers into one per `(channel, device)`.
/// Leading-edge: the first trigger after a window last elapsed, or was given
/// back (see [`Opened`]), opens the window and records `now`; every other
/// trigger for that same pair inside the window is covered by it.
///
/// Keyed on the pair, not the channel alone: one recipient's window must never
/// silence a different recipient's wake. And on the device, not the person: a
/// push tried again for the phone only must not silence the tablet.
///
/// A mention is not collapsed into a window a plain message opened: it is the
/// one push a recipient asked for by name, so it reopens the window as a
/// mention window instead.
pub(super) struct Debounce {
    window_ms: i64,
    last_fired: Mutex<HashMap<(ChannelId, DeviceId), Window>>,
}

/// The message that asks for a push.
#[derive(Clone, Copy)]
pub(super) struct Asking {
    pub(super) message_id: MessageId,
    pub(super) is_mention: bool,
}

#[derive(Clone)]
struct Window {
    opened_at: i64,
    by: Asking,
    is_delivered: watch::Receiver<bool>,
}

/// What a trigger finds.
pub(super) enum Trigger {
    Fires(Opened),
    Covered(Covering),
}

/// A window its trigger has opened. Dropped without [`Debounce::delivered`], it counts as failed
/// for everything it covered; [`Debounce::release`] also lets the next trigger fire.
pub(super) struct Opened(watch::Sender<bool>);

/// The push that stands for a burst, which may still be on its way.
pub(super) struct Covering {
    pub(super) by: MessageId,
    is_delivered: watch::Receiver<bool>,
}

impl Covering {
    /// Whether that push reached the device, as soon as that is known.
    pub(super) async fn was_delivered(mut self) -> bool {
        self.is_delivered
            .wait_for(|is_delivered| *is_delivered)
            .await
            .is_ok()
    }
}

/// Past this many open windows, elapsed ones are swept on the next insert, so
/// the map tracks recent pairs rather than every pair ever pushed.
const PRUNE_ABOVE: usize = 4_096;

impl Debounce {
    pub(super) fn new(window_ms: i64) -> Self {
        Self {
            window_ms,
            last_fired: Mutex::new(HashMap::new()),
        }
    }

    /// Attempts to open a window for `(channel_id, device_id)`. Whoever gets [`Trigger::Fires`]
    /// owns the window and says how its push ended.
    pub(super) fn trigger(
        &self,
        channel_id: ChannelId,
        device_id: DeviceId,
        asking: Asking,
    ) -> Trigger {
        self.trigger_at(channel_id, device_id, now_ms(), asking)
    }

    /// [`Self::trigger`] with an explicit clock, for deterministic tests.
    pub(super) fn trigger_at(
        &self,
        channel_id: ChannelId,
        device_id: DeviceId,
        now: i64,
        asking: Asking,
    ) -> Trigger {
        let mut last_fired = self.lock();
        let key = (channel_id, device_id);
        let covering = last_fired.get(&key).filter(|window| {
            (0..self.window_ms).contains(&(now - window.opened_at))
                && (window.by.is_mention || !asking.is_mention)
        });
        if let Some(window) = covering {
            return Trigger::Covered(Covering {
                by: window.by.message_id,
                is_delivered: window.is_delivered.clone(),
            });
        }
        if last_fired.len() >= PRUNE_ABOVE {
            last_fired.retain(|_, window| (0..self.window_ms).contains(&(now - window.opened_at)));
        }
        let (tell, is_delivered) = watch::channel(false);
        let window = Window {
            opened_at: now,
            by: asking,
            is_delivered,
        };
        last_fired.insert(key, window);
        Trigger::Fires(Opened(tell))
    }

    /// The push reached the device, so the window stays shut until it elapses.
    pub(super) fn delivered(opened: Opened) {
        opened.0.send_replace(true);
    }

    /// Gives back a window whose push did not reach the device, so the
    /// next trigger for it is not suppressed by a burst whose
    /// leading edge failed. A no-op if the window has already moved on (it
    /// elapsed naturally and was re-opened by a later, successful trigger),
    /// so a late release from a slow delivery task can never
    /// claw back a newer window.
    pub(super) fn release(&self, channel_id: ChannelId, device_id: DeviceId, opened: Opened) {
        let mut last_fired = self.lock();
        let key = (channel_id, device_id);
        let mine = opened.0.subscribe();
        let is_mine = |window: &Window| window.is_delivered.same_channel(&mine);
        if last_fired.get(&key).is_some_and(is_mine) {
            last_fired.remove(&key);
        }
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<(ChannelId, DeviceId), Window>> {
        match self.last_fired.lock() {
            Ok(guard) => guard,
            Err(poisoned) => poisoned.into_inner(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn asking(is_mention: bool) -> Asking {
        Asking {
            message_id: MessageId::generate(),
            is_mention,
        }
    }

    fn device() -> DeviceId {
        DeviceId::generate()
    }

    impl Debounce {
        fn try_fire_at(
            &self,
            channel: ChannelId,
            device: DeviceId,
            now: i64,
            mention: bool,
        ) -> Option<Opened> {
            match self.trigger_at(channel, device, now, asking(mention)) {
                Trigger::Fires(opened) => Some(opened),
                Trigger::Covered(_) => None,
            }
        }
    }

    #[test]
    fn debounce_collapses_a_burst_then_reopens() {
        let debounce = Debounce::new(1_000);
        let channel = ChannelId::generate();
        let bob = device();
        assert!(
            debounce.try_fire_at(channel, bob, 0, false).is_some(),
            "first trigger fires"
        );
        assert!(
            debounce.try_fire_at(channel, bob, 500, false).is_none(),
            "inside the window is suppressed"
        );
        assert!(
            debounce.try_fire_at(channel, bob, 999, false).is_none(),
            "still inside the window"
        );
        assert!(
            debounce.try_fire_at(channel, bob, 1_000, false).is_some(),
            "the window has fully elapsed"
        );
    }

    #[test]
    fn a_window_opened_before_a_clock_stepped_back_does_not_suppress() {
        let debounce = Debounce::new(1_000);
        let (channel, bob) = (ChannelId::generate(), device());
        assert!(
            debounce
                .try_fire_at(channel, bob, 10_000_000, false)
                .is_some()
        );
        assert!(debounce.try_fire_at(channel, bob, 5_000, false).is_some());
    }

    #[test]
    fn debounce_is_independent_per_channel() {
        let debounce = Debounce::new(1_000);
        let a = ChannelId::generate();
        let b = ChannelId::generate();
        let bob = device();
        assert!(debounce.try_fire_at(a, bob, 0, false).is_some());
        // A burst in channel a does not suppress channel b.
        assert!(debounce.try_fire_at(b, bob, 0, false).is_some());
        assert!(debounce.try_fire_at(a, bob, 100, false).is_none());
    }

    /// Regression: the debounce used to be keyed on channel alone, so a window
    /// opened by one recipient's message silenced every other recipient in the
    /// same channel for the rest of that window.
    #[test]
    fn debounce_is_independent_per_device() {
        let debounce = Debounce::new(1_000);
        let channel = ChannelId::generate();
        let bob = device();
        let carol = device();
        assert!(debounce.try_fire_at(channel, bob, 0, false).is_some());
        assert!(
            debounce.try_fire_at(channel, carol, 50, false).is_some(),
            "bob's open window must not suppress carol's wake"
        );
        assert!(
            debounce.try_fire_at(channel, bob, 100, false).is_none(),
            "bob's own burst is still collapsed"
        );
    }

    /// Regression: a leading trigger that ends up delivering nobody anything
    /// (a relay error, or every device filtered out) used to spend the window
    /// regardless, dropping the next message's wake outright instead of merely
    /// collapsing it.
    #[test]
    fn release_reopens_the_window_immediately() {
        let debounce = Debounce::new(1_000);
        let channel = ChannelId::generate();
        let bob = device();
        let fired_at = debounce
            .try_fire_at(channel, bob, 0, false)
            .expect("first trigger fires");
        debounce.release(channel, bob, fired_at);
        assert!(
            debounce.try_fire_at(channel, bob, 1, false).is_some(),
            "a window that delivered nothing must not suppress the very next trigger"
        );
    }

    #[test]
    fn release_does_not_clobber_a_newer_window() {
        let debounce = Debounce::new(1_000);
        let channel = ChannelId::generate();
        let bob = device();
        let stale_fired_at = debounce.try_fire_at(channel, bob, 0, false).unwrap();
        // The window elapses naturally and opens again for a later message.
        assert!(debounce.try_fire_at(channel, bob, 1_000, false).is_some());
        // A late release from the first task must not tear the second down.
        debounce.release(channel, bob, stale_fired_at);
        assert!(
            debounce.try_fire_at(channel, bob, 1_500, false).is_none(),
            "the newer window must still be in effect"
        );
    }

    #[test]
    fn a_mention_is_not_collapsed_into_a_plain_message_window() {
        let debounce = Debounce::new(10_000);
        let (channel, bob) = (ChannelId::generate(), device());
        assert!(debounce.try_fire_at(channel, bob, 0, false).is_some());
        assert!(
            debounce.try_fire_at(channel, bob, 5_000, true).is_some(),
            "the mention was dropped by the plain-message window"
        );
        assert!(debounce.try_fire_at(channel, bob, 6_000, true).is_none());
        assert!(debounce.try_fire_at(channel, bob, 7_000, false).is_none());
    }

    #[test]
    fn elapsed_windows_are_swept_once_the_map_grows() {
        let debounce = Debounce::new(1_000);
        let channel = ChannelId::generate();
        for _ in 0..PRUNE_ABOVE {
            debounce.try_fire_at(channel, device(), 0, false);
        }
        debounce.try_fire_at(channel, device(), 5_000, false);
        assert_eq!(
            debounce.lock().len(),
            1,
            "elapsed windows were kept forever"
        );
    }

    #[tokio::test]
    async fn whoever_is_covered_learns_how_the_covering_push_ended() {
        let debounce = Debounce::new(1_000);
        let channel = ChannelId::generate();
        for is_delivered in [true, false] {
            let phone = device();
            let opened = debounce.try_fire_at(channel, phone, 0, false).unwrap();
            let Trigger::Covered(covering) = debounce.trigger_at(channel, phone, 1, asking(false))
            else {
                panic!("not covered");
            };
            match is_delivered {
                true => Debounce::delivered(opened),
                false => debounce.release(channel, phone, opened),
            }
            assert_eq!(covering.was_delivered().await, is_delivered);
        }
    }
}
