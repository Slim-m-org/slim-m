// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! First messages from many new people at once. Each device hears the first [`ALONE`] new
//! conversations of a window as usual; the rest are held and told as one count when it closes.
//!
//! The message that made a conversation wait keeps its row in [`super::outbox`] until the summary
//! is out, so neither a killed server nor an unreachable relay loses it. A stop sends what is held.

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
/// The newest message of a held conversation, enough to ask again whether it is still wanted.
#[derive(Clone, Copy)]
pub(super) struct Held {
    pub(super) author_id: UserId,
    pub(super) message_id: MessageId,
    pub(super) seq: Seq,
}

struct Window {
    alone: Vec<ChannelId>,
    held: HashMap<ChannelId, Held>,
    /// Says true once the summary is out; dropped without that, it did not get through.
    is_told: watch::Sender<bool>,
}

/// The summary a held message waits for.
#[derive(Debug)]
pub(super) struct Telling {
    pub(super) device_id: DeviceId,
    is_told: watch::Receiver<bool>,
}

impl Telling {
    /// Whether the summary got through, as soon as that is known.
    pub(super) async fn was_told(mut self) -> bool {
        self.is_told.wait_for(|is_told| *is_told).await.is_ok()
    }
}

/// Where a new conversation's message goes.
#[derive(Debug)]
pub(super) struct Place {
    /// Whether the summary stands for it, so it is not pushed.
    pub(super) is_held: bool,
    /// Only for the first held message of a conversation, which bounds how many wait.
    pub(super) telling: Option<Telling>,
    /// Whether it opened the window, so the caller has to see it closed.
    pub(super) opened: bool,
}

pub(super) struct NewContacts {
    window: Duration,
    devices: Mutex<HashMap<DeviceId, Window>>,
}

impl NewContacts {
    pub(super) fn new(window: Duration) -> Self {
        Self {
            window,
            devices: Mutex::default(),
        }
    }

    pub(super) fn place(&self, device_id: DeviceId, channel_id: ChannelId, held: Held) -> Place {
        let mut devices = self.lock();
        let opened = !devices.contains_key(&device_id);
        let window = devices.entry(device_id).or_insert_with(|| Window {
            alone: Vec::new(),
            held: HashMap::new(),
            is_told: watch::Sender::new(false),
        });
        if !window.alone.contains(&channel_id) && window.alone.len() < ALONE {
            window.alone.push(channel_id);
        }
        let is_held = !window.alone.contains(&channel_id);
        let has_room = window.held.len() < MAX_HELD || window.held.contains_key(&channel_id);
        let mut telling = None;
        if is_held && has_room && window.held.insert(channel_id, held).is_none() {
            telling = Some(Telling {
                device_id,
                is_told: window.is_told.subscribe(),
            });
        }
        Place {
            is_held,
            telling,
            opened,
        }
    }

    fn take(&self, device_id: DeviceId) -> Option<Window> {
        self.lock().remove(&device_id)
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
    /// One of the held conversations: an app that does not know `summary` opens it on a tap.
    channel_id: String,
    sent_at: i64,
    /// How many conversations there are; an app that knows it opens All messages.
    summary: usize,
    /// `sender` and `body` are how an app that does not know `summary` shows it; they name nobody.
    sender: &'static str,
    body: String,
}

impl SummaryEnvelope {
    fn new(count: usize, newest: ChannelId) -> Self {
        let plural = if count == 1 { "" } else { "s" };
        Self {
            domain: DOMAIN,
            version: ENVELOPE_VERSION,
            kind: PushKind::Message,
            channel_id: newest.to_string(),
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
    let Some(Window { held, is_told, .. }) = closing.contacts.take(closing.device_id) else {
        return;
    };
    match send_summary(&closing, held).await {
        Ok(true) => drop(is_told.send_replace(true)),
        Ok(false) => tracing::info!("push: the relay did not take a summary; tried again later"),
        Err(err) => tracing::warn!(error = %err, "push: could not send a summary"),
    }
}

/// False when the relay did not take it for now.
async fn send_summary(closing: &Closing, held: HashMap<ChannelId, Held>) -> anyhow::Result<bool> {
    let mut wanted = Vec::new();
    for (channel_id, held) in held {
        if is_still_wanted(closing, channel_id, held).await? {
            wanted.push((held.message_id.0, channel_id));
        }
    }
    let Some(&(_, newest)) = wanted.iter().max_by_key(|(message_id, _)| *message_id) else {
        return Ok(true);
    };
    let now = now_ms();
    let targets = closing.store.push_targets(&[closing.user_id]).await?;
    let plaintext = serde_json::to_vec(&SummaryEnvelope::new(wanted.len(), newest))?;
    let messages: Vec<_> = targets
        .iter()
        .filter(|target| target.device_id == closing.device_id)
        .filter(|target| !deliver::is_foreground_and_recent(target, now))
        .filter_map(|target| seal_to(target, TokenSlot::Push, PushKind::Message, &plaintext))
        .collect();
    if messages.is_empty() {
        return Ok(true);
    }
    let sent =
        dispatch::send_and_prune(&closing.enabled, &closing.store, &messages, "summary").await;
    Ok(sent.was_answered && sent.waiting.is_empty())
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

    #[tokio::test]
    async fn only_the_first_message_of_a_held_conversation_waits_and_learns_how_it_ended() {
        let contacts = NewContacts::new(DEFAULT_WINDOW);
        let (device, channel) = (DeviceId::generate(), ChannelId::generate());
        for _ in 0..ALONE {
            let place = contacts.place(device, ChannelId::generate(), held());
            assert!(place.telling.is_none());
        }
        let first = contacts.place(device, channel, held()).telling.unwrap();
        let second = contacts.place(device, channel, held());
        assert!(second.is_held && second.telling.is_none());
        drop(contacts.take(device));
        assert!(!first.was_told().await);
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
        assert_eq!(contacts.take(device).unwrap().held.len(), MAX_HELD);
        assert!(contacts.lock().is_empty());
    }
}
