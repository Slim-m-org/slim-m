// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! First messages from many new people at once. Each device hears the first [`ALONE`] new
//! conversations of a window as usual; the rest are held and told as one count when it closes.
//!
//! Held in memory only: a restart forgets it, and a stop sends what is held.

use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::Duration;

use serde::Serialize;
use tokio::sync::watch;

use super::attention::narrow_for_attention;
use super::envelope::{DOMAIN, ENVELOPE_VERSION, PushKind};
use super::outbox::Outbox;
use super::sealing::{TokenSlot, seal_to};
use super::{Enabled, SentMessage, compose, deliver, dispatch};
use crate::ids::{ChannelId, DeviceId, MessageId, Seq, UserId};
use crate::presence::PresenceTracker;
use crate::store::{Store, now_ms};

/// How many new conversations of one window are pushed one by one.
const ALONE: usize = 3;
pub(super) const DEFAULT_WINDOW: Duration = Duration::from_secs(60);
/// The most conversations one window counts, which bounds what a flood can make us hold.
const MAX_HELD: usize = 500;
/// What the app opens All messages for, in place of a channel id.
const ALL_MESSAGES: &str = "all-messages";

/// The newest message of a held conversation, enough to ask again whether it is still wanted.
#[derive(Clone, Copy)]
pub(super) struct Held {
    pub(super) author_id: UserId,
    pub(super) message_id: MessageId,
    pub(super) seq: Seq,
}

#[derive(Default)]
struct Window {
    alone: Vec<ChannelId>,
    held: HashMap<ChannelId, Held>,
}

/// Where a new conversation's message goes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) struct Place {
    /// Whether it waits for the summary instead of being pushed.
    pub(super) is_held: bool,
    /// Whether it opened the window, so the caller has to see it closed.
    pub(super) opened: bool,
}

pub(super) struct NewContacts {
    window: Duration,
    devices: Mutex<HashMap<DeviceId, Window>>,
    /// Windows holding something that has not been sent yet.
    unsent: watch::Sender<usize>,
}

impl NewContacts {
    pub(super) fn new(window: Duration) -> Self {
        Self {
            window,
            devices: Mutex::default(),
            unsent: watch::Sender::new(0),
        }
    }

    pub(super) fn place(&self, device_id: DeviceId, channel_id: ChannelId, held: Held) -> Place {
        let mut devices = self.lock();
        let opened = !devices.contains_key(&device_id);
        let window = devices.entry(device_id).or_default();
        if !window.alone.contains(&channel_id) && window.alone.len() < ALONE {
            window.alone.push(channel_id);
        }
        let is_held = !window.alone.contains(&channel_id);
        let has_room = window.held.len() < MAX_HELD || window.held.contains_key(&channel_id);
        if is_held && has_room {
            if window.held.is_empty() {
                self.unsent.send_modify(|count| *count += 1);
            }
            window.held.insert(channel_id, held);
        }
        Place { is_held, opened }
    }

    fn take(&self, device_id: DeviceId) -> HashMap<ChannelId, Held> {
        let window = self.lock().remove(&device_id);
        window.map(|window| window.held).unwrap_or_default()
    }

    /// Ends once no window holds anything unsent.
    pub(super) async fn all_sent(&self) {
        // The sender lives in `self`, so the wait cannot fail.
        let _ = self.unsent.subscribe().wait_for(|count| *count == 0).await;
    }

    fn lock(&self) -> MutexGuard<'_, HashMap<DeviceId, Window>> {
        self.devices.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

#[derive(Serialize)]
struct SummaryEnvelope {
    domain: &'static str,
    version: u8,
    kind: PushKind,
    channel_id: &'static str,
    sent_at: i64,
    summary: usize,
    /// `sender` and `body` are how an app that does not know `summary` shows it; they name nobody.
    sender: &'static str,
    body: String,
}

impl SummaryEnvelope {
    fn new(count: usize) -> Self {
        let plural = if count == 1 { "" } else { "s" };
        Self {
            domain: DOMAIN,
            version: ENVELOPE_VERSION,
            kind: PushKind::Message,
            channel_id: ALL_MESSAGES,
            sent_at: now_ms(),
            summary: count,
            sender: "New messages",
            body: format!("{count} new conversation{plural}"),
        }
    }
}

/// What a window's close needs.
pub(super) struct Closing {
    pub(super) enabled: Arc<Enabled>,
    pub(super) contacts: Arc<NewContacts>,
    pub(super) outbox: Arc<Outbox>,
    pub(super) store: Store,
    pub(super) presence: PresenceTracker,
    pub(super) user_id: UserId,
    pub(super) device_id: DeviceId,
}

/// Waits the window out, or for the server to stop, and sends the summary of what it holds.
pub(super) async fn close(closing: Closing) {
    tokio::select! {
        () = tokio::time::sleep(closing.contacts.window) => {}
        () = closing.outbox.stopping() => {}
    }
    let held = closing.contacts.take(closing.device_id);
    if held.is_empty() {
        return;
    }
    if let Err(err) = send_summary(&closing, held).await {
        tracing::warn!(error = %err, "push: could not send a summary");
    }
    closing.contacts.unsent.send_modify(|count| *count -= 1);
}

async fn send_summary(closing: &Closing, held: HashMap<ChannelId, Held>) -> anyhow::Result<()> {
    let mut count = 0;
    for (channel_id, held) in held {
        count += usize::from(is_still_wanted(closing, channel_id, held).await?);
    }
    if count == 0 {
        return Ok(());
    }
    let now = now_ms();
    let targets = closing.store.push_targets(&[closing.user_id]).await?;
    let plaintext = serde_json::to_vec(&SummaryEnvelope::new(count))?;
    let messages: Vec<_> = targets
        .iter()
        .filter(|target| target.device_id == closing.device_id)
        .filter(|target| !deliver::is_foreground_and_recent(target, now))
        .filter_map(|target| seal_to(target, TokenSlot::Push, PushKind::Message, &plaintext))
        .collect();
    dispatch::send_and_prune(&closing.enabled, &closing.store, &messages, "summary").await;
    Ok(())
}

/// Read, answered, deleted, blocked or muted meanwhile, a conversation leaves the count.
async fn is_still_wanted(
    closing: &Closing,
    channel_id: ChannelId,
    held: Held,
) -> anyhow::Result<bool> {
    let (store, user_id) = (&closing.store, closing.user_id);
    let Some(message) = store.message(held.message_id).await? else {
        return Ok(false);
    };
    if !store.is_first_contact(channel_id, user_id).await? {
        return Ok(false);
    }
    let sent = SentMessage {
        channel_id,
        author_id: held.author_id,
        message_id: held.message_id,
        seq: held.seq,
        content: message.content,
        presence: closing.presence.clone(),
        reply_ping: None,
        mass_authority: None,
        mention_only: None,
    };
    let (mut readers, _) = compose::audience(store, &sent, Some(HashSet::new())).await?;
    readers.retain(|reader| *reader == user_id);
    let viewing = closing.presence.viewing();
    let readers = narrow_for_attention(store, channel_id, held.seq, &viewing, readers).await?;
    Ok(!readers.is_empty())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn held() -> Held {
        Held {
            author_id: UserId::generate(),
            message_id: MessageId::generate(),
            seq: Seq(1),
        }
    }

    #[test]
    fn the_first_three_conversations_stay_alone_and_the_window_holds_a_bounded_rest() {
        let contacts = NewContacts::new(DEFAULT_WINDOW);
        let device = DeviceId::generate();
        let first = ChannelId::generate();
        assert!(contacts.place(device, first, held()).opened);
        for _ in 1..ALONE {
            let place = contacts.place(device, ChannelId::generate(), held());
            assert!(!place.is_held && !place.opened);
        }
        assert!(!contacts.place(device, first, held()).is_held);
        for _ in 0..MAX_HELD + 10 {
            assert!(
                contacts
                    .place(device, ChannelId::generate(), held())
                    .is_held
            );
        }
        assert_eq!(contacts.take(device).len(), MAX_HELD);
        assert!(contacts.lock().is_empty());
    }
}
