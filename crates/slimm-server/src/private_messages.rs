// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Bots' private answers for as long as they can still be used, in memory only.
//!
//! Decision 0037 keeps such a message out of the database. Its buttons and its
//! edits still need to know what was sent and to whom, for the quarter of an
//! hour an interaction lives.

use std::collections::{BTreeMap, HashMap};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use tokio::sync::Notify;

use crate::components::layout;
use crate::components::{ComponentRow, INTERACTION_WINDOW_MS};
use crate::ephemeral::EphemeralMessage;
use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::now_ms;

mod kept;
pub(crate) use kept::KeptAnswer;

/// Above this many held messages, expired ones are dropped on the next send.
const SWEEP_ABOVE: usize = 256;
/// What one bot may have held, and all together. Past it the oldest stop working early.
const PER_BOT: Weight = Weight {
    messages: 1_000,
    bytes: 8 * 1024 * 1024,
};
const IN_ALL: Weight = Weight {
    messages: 10_000,
    bytes: 64 * 1024 * 1024,
};

#[derive(Debug, Clone, Copy, Default)]
struct Weight {
    messages: usize,
    bytes: usize,
}

impl Weight {
    fn exceeds(self, most: Weight) -> bool {
        self.messages > most.messages || self.bytes > most.bytes
    }
}

/// When the bot last said that files are there for its message, and until when they were kept.
#[derive(Debug, Clone, Copy)]
struct Kept {
    at: i64,
    until: i64,
}

#[derive(Debug, Clone)]
pub struct Held {
    pub message: Arc<EphemeralMessage>,
    pub recipient_id: UserId,
    expires_at: i64,
    /// What the Discord-compatible API keeps beside it.
    pub extras: Option<String>,
    /// The size of `message` as it was sent.
    bytes: usize,
    /// Those of its files that are the bot's own uploads. They are there for this message.
    pub own_files: Vec<String>,
    files_kept: Kept,
}

/// A file whose last private message is gone, for whoever deletes it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EndedFile {
    pub bot: UserId,
    pub id: String,
    /// The bot had uploaded it by then. A later upload is for something else.
    pub uploaded_by: i64,
    /// Until when the message had it kept. Kept longer, it is there for a newer message.
    pub kept_until: i64,
}

impl Held {
    fn weight(&self) -> usize {
        self.bytes + self.extras.as_ref().map_or(0, String::len)
    }
}

/// Every held message, oldest first, since the server makes the ids; and what they add up to.
#[derive(Default)]
struct Shelf {
    held: BTreeMap<MessageId, Held>,
    bots: HashMap<UserId, Weight>,
    all: Weight,
    ended: Vec<EndedFile>,
}

impl Shelf {
    fn put(&mut self, held: Held) {
        self.take(held.message.id);
        let bot = held.message.author_id;
        for sum in [self.bots.entry(bot).or_default(), &mut self.all] {
            sum.messages += 1;
            sum.bytes += held.weight();
        }
        self.held.insert(held.message.id, held);
        while self.bots.get(&bot).is_some_and(|sum| sum.exceeds(PER_BOT)) {
            let theirs = |held: &&Held| held.message.author_id == bot;
            let oldest = self.held.values().find(theirs).map(|held| held.message.id);
            let Some(oldest) = oldest else { break };
            self.end(oldest);
        }
        while self.all.exceeds(IN_ALL) {
            let Some(oldest) = self.held.keys().next().copied() else {
                break;
            };
            self.end(oldest);
        }
    }

    fn take(&mut self, id: MessageId) -> Option<Held> {
        let held = self.held.remove(&id)?;
        let bot = held.message.author_id;
        for sum in [self.bots.entry(bot).or_default(), &mut self.all] {
            sum.messages -= 1;
            sum.bytes -= held.weight();
        }
        if self.bots.get(&bot).is_some_and(|sum| sum.messages == 0) {
            self.bots.remove(&bot);
        }
        Some(held)
    }

    /// Takes a message for good.
    fn end(&mut self, id: MessageId) {
        let Some(gone) = self.take(id) else { return };
        for file in gone.own_files {
            self.end_file(gone.message.author_id, file, gone.files_kept);
        }
    }

    /// Leaves the file to another message that has it too, or else to whoever deletes it.
    fn end_file(&mut self, bot: UserId, id: String, kept: Kept) {
        let has_it =
            |held: &&mut Held| held.message.author_id == bot && held.own_files.contains(&id);
        match self.held.values_mut().find(has_it) {
            Some(other) => {
                let theirs = &mut other.files_kept;
                theirs.at = theirs.at.max(kept.at);
                theirs.until = theirs.until.max(kept.until);
            }
            None => self.ended.push(EndedFile {
                bot,
                id,
                uploaded_by: kept.at,
                kept_until: kept.until,
            }),
        }
    }

    /// An edit keeps a message under its old id, so an expired one may follow a live one.
    fn sweep(&mut self, now: i64) {
        let expired = self.held.values().filter(|held| held.expires_at <= now);
        let expired: Vec<_> = expired.map(|held| held.message.id).collect();
        for id in expired {
            self.end(id);
        }
    }
}

#[derive(Clone, Default)]
pub struct PrivateMessages {
    shelf: Arc<Mutex<Shelf>>,
    has_ended: Arc<Notify>,
}

impl PrivateMessages {
    fn shelf(&self) -> MutexGuard<'_, Shelf> {
        self.shelf.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Keeps a new message, or the new form of one already held. `own_files` are those of its
    /// files that the bot uploaded, and until when they are kept.
    pub fn hold(
        &self,
        recipient_id: UserId,
        message: Arc<EphemeralMessage>,
        (own_files, kept_until): (Vec<String>, i64),
    ) {
        let now = now_ms();
        let kept = Kept {
            at: now,
            until: kept_until,
        };
        let bytes = message.size();
        let mut shelf = self.shelf();
        if shelf.all.messages > SWEEP_ABOVE {
            shelf.sweep(now);
        }
        let bot = message.author_id;
        let (extras, before, files_before) = match shelf.take(message.id) {
            Some(before) => (before.extras, before.own_files, before.files_kept),
            None => (None, Vec::new(), kept),
        };
        let mut dropped = before;
        dropped.retain(|file| !own_files.contains(file));
        shelf.put(Held {
            recipient_id,
            expires_at: now + INTERACTION_WINDOW_MS,
            extras,
            bytes,
            message,
            own_files,
            files_kept: kept,
        });
        for file in dropped {
            shelf.end_file(bot, file, files_before);
        }
        self.tell(&shelf);
    }

    fn tell(&self, shelf: &Shelf) {
        if !shelf.ended.is_empty() {
            self.has_ended.notify_one();
        }
    }

    /// Until a file has ended, which a message running out does not say.
    pub(crate) async fn file_ended(&self) {
        self.has_ended.notified().await;
    }

    /// The files whose messages are gone, once.
    pub fn take_ended(&self, now: i64) -> Vec<EndedFile> {
        let mut shelf = self.shelf();
        shelf.sweep(now);
        std::mem::take(&mut shelf.ended)
    }

    /// The channels in which a message shows a bot's own file to `person`, and its name there.
    pub(crate) fn file_for(&self, person: UserId, id: &str, now: i64) -> Vec<(ChannelId, String)> {
        let shelf = self.shelf();
        let shows = |held: &&Held| {
            held.recipient_id == person
                && held.expires_at > now
                && held.own_files.iter().any(|own| own == id)
        };
        let shown = shelf.held.values().filter(shows).filter_map(|held| {
            let message = &held.message;
            let file = message.attachments.iter().find(|file| file.id == id)?;
            Some((message.channel_id, file.filename.clone()))
        });
        shown.collect()
    }

    pub fn get(&self, id: MessageId) -> Option<Held> {
        let held = self.shelf().held.get(&id).cloned();
        held.filter(|held| held.expires_at > now_ms())
    }

    /// The messages of one bot that can still be used.
    pub fn of(&self, bot: UserId) -> Vec<MessageId> {
        let (shelf, now) = (self.shelf(), now_ms());
        let theirs = |held: &&Held| held.message.author_id == bot && held.expires_at > now;
        let theirs = shelf.held.values().filter(theirs);
        theirs.map(|held| held.message.id).collect()
    }

    pub fn set_extras(&self, id: MessageId, extras: Option<String>) {
        let mut shelf = self.shelf();
        if let Some(held) = shelf.take(id) {
            shelf.put(Held { extras, ..held });
        }
    }

    pub fn forget(&self, id: MessageId) {
        let mut shelf = self.shelf();
        shelf.end(id);
        self.tell(&shelf);
    }

    /// The controls on `id` in `channel`, for the one person who sees them.
    pub fn controls_for(
        &self,
        (channel, id): (ChannelId, MessageId),
        person: UserId,
    ) -> Option<(UserId, Vec<ComponentRow>)> {
        let held = self.get(id).filter(|held| held.recipient_id == person)?;
        let message = held.message;
        let controls = match &message.layout {
            Some(layout) => layout::controls(&layout.pieces),
            None => message.components.clone(),
        };
        (message.channel_id == channel).then_some((message.author_id, controls))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store::AttachmentSummary;
    use uuid::Uuid;

    fn message(bot: u128, text: usize) -> Arc<EphemeralMessage> {
        Arc::new(EphemeralMessage {
            id: MessageId(Uuid::now_v7()),
            channel_id: ChannelId(Uuid::nil()),
            author_id: UserId(Uuid::from_u128(bot)),
            author_display_name: String::new(),
            content: "x".repeat(text),
            in_reply_to_id: MessageId(Uuid::nil()),
            created_at: 0,
            attachments: Vec::new(),
            embeds: Vec::new(),
            components: Vec::new(),
            layout: None,
        })
    }

    #[test]
    fn a_bot_that_sends_without_end_pushes_out_its_own_oldest_only() {
        let held = PrivateMessages::default();
        let person = UserId(Uuid::from_u128(9));
        let (other, first) = (message(1, 1), message(2, 1));
        held.hold(person, other.clone(), none());
        held.hold(person, first.clone(), none());
        for _ in 0..PER_BOT.messages {
            held.hold(person, message(2, 1), none());
        }
        assert!(held.get(first.id).is_none() && held.get(other.id).is_some());
        assert_eq!(held.of(UserId(Uuid::from_u128(2))).len(), PER_BOT.messages);
    }

    #[test]
    fn long_texts_and_what_is_kept_beside_them_count_too() {
        let held = PrivateMessages::default();
        let person = UserId(Uuid::from_u128(9));
        let first = message(2, PER_BOT.bytes / 2);
        held.hold(person, first.clone(), none());
        let second = message(2, 1);
        held.hold(person, second.clone(), none());
        held.set_extras(second.id, Some("x".repeat(PER_BOT.bytes / 2)));
        assert!(held.get(first.id).is_none() && held.get(second.id).is_some());
        held.forget(second.id);
        let shelf = held.shelf();
        assert_eq!(
            (shelf.all.messages, shelf.all.bytes, shelf.bots.len()),
            (0, 0, 0)
        );
    }

    fn own(names: &[&str]) -> (Vec<String>, i64) {
        let names = names.iter().map(|&name| name.to_owned());
        (names.collect(), now_ms())
    }

    fn none() -> (Vec<String>, i64) {
        own(&[])
    }

    fn ended(held: &PrivateMessages, now: i64) -> Vec<String> {
        let ended = held.take_ended(now).into_iter();
        ended.map(|file| file.id).collect()
    }

    #[test]
    fn a_file_is_shown_until_its_message_runs_out() {
        let held = PrivateMessages::default();
        let person = UserId(Uuid::from_u128(9));
        let file = AttachmentSummary {
            id: "a".to_owned(),
            filename: "a.txt".to_owned(),
            content_type: "text/plain".to_owned(),
            size: 1,
            spoiler: false,
            original: None,
            voice: None,
            transcript: None,
            video: None,
            gif: None,
        };
        let mut with_file = EphemeralMessage::clone(&message(2, 1));
        with_file.attachments = vec![file];
        held.hold(person, Arc::new(with_file), own(&["a"]));
        let shown = |person, after| held.file_for(person, "a", now_ms() + after).len();
        assert_eq!(shown(person, INTERACTION_WINDOW_MS - 60_000), 1);
        assert_eq!(shown(person, INTERACTION_WINDOW_MS + 1), 0);
        assert_eq!(shown(UserId(Uuid::from_u128(8)), 0), 0);
    }

    #[test]
    fn a_file_ends_with_the_last_message_that_has_it() {
        let held = PrivateMessages::default();
        let person = UserId(Uuid::from_u128(9));
        let (first, second) = (message(2, 1), message(2, 1));
        held.hold(person, first.clone(), own(&["a", "b"]));
        held.hold(person, second.clone(), own(&["b"]));
        held.hold(person, message(1, 1), own(&["b"]));
        held.forget(first.id);
        assert_eq!(ended(&held, now_ms()), ["a"]);
        held.forget(second.id);
        assert_eq!(ended(&held, now_ms()), ["b"], "another bot's is its own");
        assert_eq!(ended(&held, now_ms()), [""; 0], "once");
        assert_eq!(ended(&held, now_ms() + INTERACTION_WINDOW_MS), ["b"]);
    }

    #[test]
    fn an_edit_ends_only_the_files_it_drops() {
        let held = PrivateMessages::default();
        let person = UserId(Uuid::from_u128(9));
        let one = message(2, 1);
        held.hold(person, one.clone(), own(&["a", "b"]));
        held.hold(person, one.clone(), own(&["b", "c"]));
        assert_eq!(ended(&held, now_ms()), ["a"]);
    }

    #[test]
    fn a_message_pushed_out_takes_its_files_along() {
        let held = PrivateMessages::default();
        let person = UserId(Uuid::from_u128(9));
        held.hold(person, message(2, 1), own(&["a"]));
        for _ in 0..PER_BOT.messages {
            held.hold(person, message(2, 1), none());
        }
        assert_eq!(ended(&held, now_ms()), ["a"]);
    }

    #[test]
    fn the_file_left_to_another_message_counts_as_uploaded_and_kept_as_the_later_of_the_two() {
        let held = PrivateMessages::default();
        let person = UserId(Uuid::from_u128(9));
        let (first, second) = (message(2, 1), message(2, 1));
        held.hold(person, first.clone(), own(&["a"]));
        held.hold(person, second.clone(), own(&["a"]));
        let later = now_ms() + 5;
        let mut shelf = held.shelf();
        shelf.held.get_mut(&second.id).unwrap().files_kept = Kept {
            at: later,
            until: later + 1,
        };
        drop(shelf);
        held.forget(second.id);
        held.forget(first.id);
        let ended = &held.take_ended(now_ms())[0];
        assert_eq!((ended.uploaded_by, ended.kept_until), (later, later + 1));
    }
}
