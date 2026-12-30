// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The publishing side of the hub: which channel an event goes on, the counts of what was sent,
//! and how a bulk publisher keeps from outrunning a slow subscriber.

use std::sync::atomic::Ordering;
use std::time::Duration;

use super::event_class::{is_ephemeral, sender_of};
use super::moderation_seq::is_moderation;
use super::{CHANNEL_CAPACITY, Event, Hub};
use crate::sleep::parking::{Order, Sleep};

/// Backlog a bulk publisher lets a subscriber carry before it pauses.
const PUBLISH_BACKLOG_LIMIT: usize = CHANNEL_CAPACITY / 4;
/// How long one wait for the slowest subscriber may last before publishing resumes.
const PUBLISH_BACKLOG_MAX_WAIT: Duration = Duration::from_secs(2);
const PUBLISH_BACKLOG_POLL: Duration = Duration::from_millis(5);

impl Hub {
    /// Publishes an event to every current subscriber, on the durable or the
    /// ephemeral channel according to [`is_ephemeral`]. Does nothing if there
    /// are no subscribers on that channel; never blocks or errors from the
    /// caller's point of view.
    pub fn publish(&self, event: Event) {
        self.publish_with(event, true);
    }

    /// Publishes like [`Self::publish`] but leaves the permissions epoch alone, for an
    /// update the caller knows moves nobody's permissions.
    pub fn publish_keeping_permissions(&self, event: Event) {
        self.publish_with(event, false);
    }

    fn publish_with(&self, event: Event, may_move_permissions: bool) {
        let event = if is_moderation(&event) {
            Event::Stamped {
                seq: self.moderation.advance(),
                event: Box::new(event),
            }
        } else {
            event
        };
        // Bumped before the send, so no subscriber can act on a stale answer.
        match may_move_permissions {
            true => self.outdate_answers(&event),
            false => self.outdate_places(&event),
        }
        let sender = sender_of(&event);
        if is_ephemeral(&event) {
            let _ = self.ephemeral_sender.send(event);
        } else {
            // Counted first: a socket that subscribed in between reads one too many, never one too few.
            self.published.fetch_add(1, Ordering::AcqRel);
            let _ = self.sender.send(event);
            self.sent.fetch_add(1, Ordering::AcqRel);
        }
        if let Some((channel_id, user_id)) = sender
            && self.typing.stop(channel_id, user_id)
        {
            self.publish(Event::TypingStopped {
                channel_id,
                user_id,
            });
        }
    }

    /// Durable events since the start; read after subscribing, 0 means that none was missed.
    pub fn published(&self) -> u64 {
        self.published.load(Ordering::Acquire)
    }

    /// Tells every socket the front door keeps to leave, behind all events so far and with their
    /// number: one that comes later is missing in it, and the next server notices.
    pub(crate) fn order_to_park(&self, sleep: Sleep) {
        let heard = self.sent.load(Ordering::Acquire);
        let _ = self.sender.send(Event::Park(Order { sleep, heard }));
    }

    /// Events the slowest durable subscriber has not yet taken off the channel.
    pub fn durable_backlog(&self) -> usize {
        self.sender.len()
    }

    /// Whether a durable subscriber is carrying enough backlog that a bulk publisher should pause.
    pub fn publish_backlogged(&self) -> bool {
        self.durable_backlog() >= PUBLISH_BACKLOG_LIMIT
    }

    /// Pauses a bulk publisher while a subscriber is far behind, so a big burst cannot push one
    /// past [`CHANNEL_CAPACITY`] and force it to resync. Returns false when the wait timed out,
    /// meaning a subscriber has stalled.
    pub async fn wait_for_publish_headroom(&self) -> bool {
        if self.durable_backlog() < PUBLISH_BACKLOG_LIMIT {
            tokio::task::yield_now().await;
            return true;
        }
        let deadline = tokio::time::Instant::now() + PUBLISH_BACKLOG_MAX_WAIT;
        while self.durable_backlog() >= PUBLISH_BACKLOG_LIMIT
            && tokio::time::Instant::now() < deadline
        {
            tokio::time::sleep(PUBLISH_BACKLOG_POLL).await;
        }
        self.durable_backlog() < PUBLISH_BACKLOG_LIMIT
    }

    /// Connections and consumers currently subscribed to the durable channel.
    pub fn durable_subscribers(&self) -> usize {
        self.sender.receiver_count()
    }
}

#[cfg(test)]
mod headroom_tests {
    use super::*;
    use crate::hub::MessageEvent;
    use crate::ids::{ChannelId, MessageId};
    use tokio::sync::broadcast;

    fn deleted(channel_id: ChannelId) -> Event {
        Event::Message(MessageEvent::Deleted {
            channel_id,
            message_id: MessageId::generate(),
            op_seq: None,
            batch: None,
        })
    }

    async fn slow_subscriber_lagged(paced: bool) -> bool {
        let hub = Hub::new();
        let mut rx = hub.subscribe();
        let reader = tokio::spawn(async move {
            loop {
                match rx.recv().await {
                    Err(broadcast::error::RecvError::Lagged(_)) => return true,
                    Err(_) => return false,
                    Ok(_) => tokio::time::sleep(Duration::from_millis(1)).await,
                }
            }
        });
        let channel = ChannelId::generate();
        for _ in 0..2_500 {
            if paced {
                hub.wait_for_publish_headroom().await;
            }
            hub.publish(deleted(channel));
        }
        drop(hub);
        reader.await.unwrap()
    }

    #[tokio::test]
    async fn a_burst_overruns_a_slow_subscriber_without_pacing() {
        assert!(slow_subscriber_lagged(false).await);
    }

    #[tokio::test]
    async fn pacing_keeps_a_slow_subscriber_inside_the_channel() {
        assert!(!slow_subscriber_lagged(true).await);
    }
}
