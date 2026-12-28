// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Files people gave a bot in a form, for as long as it may fetch them, in memory only.
//!
//! Such a file is on no message. The person picked it for this one bot, so nobody else gets it,
//! and it goes away when the time is over (decision 0083).

use std::collections::VecDeque;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use crate::components::INTERACTION_WINDOW_MS;
use crate::ids::{ChannelId, SessionId, UserId};
use crate::private_messages::EndedFile;

mod kept;
pub(crate) use kept::KeptFile;

/// What one person may have with bots at once, and everybody together. Past it the oldest end early.
const PER_PERSON: usize = 100;
const IN_ALL: usize = 10_000;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FormFile {
    pub bot: UserId,
    /// The sign-in the bot had then. Another token of the same bot does not get the file.
    pub session: SessionId,
    pub person: UserId,
    /// Where the form was sent. A bot that loses sight of it loses the file.
    pub channel: ChannelId,
    pub id: String,
    pub name: String,
    pub sent_at: i64,
    /// Until when the upload is kept from being swept.
    pub kept_until: i64,
}

impl FormFile {
    pub fn expires_at(&self) -> i64 {
        self.sent_at + INTERACTION_WINDOW_MS
    }
}

#[derive(Default)]
struct Shelf {
    /// Oldest first.
    held: VecDeque<FormFile>,
    ended: Vec<EndedFile>,
}

impl Shelf {
    fn end(&mut self, at: usize) {
        let Some(gone) = self.held.remove(at) else {
            return;
        };
        let same = |other: &FormFile| other.person == gone.person && other.id == gone.id;
        // Given twice, it is there for the later one.
        if !self.held.iter().any(same) {
            self.ended.push(EndedFile {
                bot: gone.person,
                id: gone.id,
                uploaded_by: gone.sent_at,
                kept_until: gone.kept_until,
            });
        }
    }

    fn sweep(&mut self, now: i64) {
        while self
            .held
            .front()
            .is_some_and(|file| file.expires_at() <= now)
        {
            self.end(0);
        }
    }
}

#[derive(Clone, Default)]
pub struct FormFiles {
    shelf: Arc<Mutex<Shelf>>,
}

impl FormFiles {
    fn shelf(&self) -> MutexGuard<'_, Shelf> {
        self.shelf.lock().unwrap_or_else(PoisonError::into_inner)
    }

    pub fn hold(&self, file: FormFile) {
        let mut shelf = self.shelf();
        shelf.sweep(file.sent_at);
        let theirs = |held: &&FormFile| held.person == file.person;
        if shelf.held.iter().filter(theirs).count() >= PER_PERSON
            && let Some(oldest) = shelf
                .held
                .iter()
                .position(|held| held.person == file.person)
        {
            shelf.end(oldest);
        }
        if shelf.held.len() >= IN_ALL {
            shelf.end(0);
        }
        shelf.held.push_back(file);
    }

    /// Every grant that lets `bot` fetch the file now.
    pub fn given_to(&self, bot: UserId, id: &str, now: i64) -> Vec<FormFile> {
        let shelf = self.shelf();
        let is_theirs =
            |file: &&FormFile| file.bot == bot && file.id == id && file.expires_at() > now;
        shelf.held.iter().filter(is_theirs).cloned().collect()
    }

    /// The files whose time is over, once.
    pub fn take_ended(&self, now: i64) -> Vec<EndedFile> {
        let mut shelf = self.shelf();
        shelf.sweep(now);
        std::mem::take(&mut shelf.ended)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use uuid::Uuid;

    fn file(person: u128, id: &str, sent_at: i64) -> FormFile {
        FormFile {
            bot: UserId(Uuid::from_u128(1)),
            session: SessionId(Uuid::nil()),
            person: UserId(Uuid::from_u128(person)),
            channel: ChannelId(Uuid::nil()),
            id: id.to_owned(),
            name: String::new(),
            sent_at,
            kept_until: sent_at,
        }
    }

    fn ended(files: &FormFiles, now: i64) -> Vec<String> {
        let ended = files.take_ended(now).into_iter();
        ended.map(|file| file.id).collect()
    }

    #[test]
    fn a_file_is_there_for_its_bot_until_its_time_is_over() {
        let files = FormFiles::default();
        files.hold(file(5, "a", 100));
        let (bot, end) = (UserId(Uuid::from_u128(1)), 100 + INTERACTION_WINDOW_MS);
        assert_eq!(files.given_to(bot, "a", end - 1).len(), 1);
        assert!(files.given_to(bot, "a", end).is_empty(), "though not swept");
        assert!(files.given_to(bot, "b", 100).is_empty());
        assert!(
            files
                .given_to(UserId(Uuid::from_u128(5)), "a", 100)
                .is_empty()
        );
        assert!(ended(&files, end - 1).is_empty());
        assert_eq!(ended(&files, end), ["a"]);
        assert!(ended(&files, end).is_empty(), "told once");
    }

    #[test]
    fn a_file_given_twice_ends_with_the_later_one() {
        let files = FormFiles::default();
        files.hold(file(5, "a", 100));
        files.hold(file(5, "a", 200));
        assert!(ended(&files, 100 + INTERACTION_WINDOW_MS).is_empty());
        let ended = files.take_ended(200 + INTERACTION_WINDOW_MS);
        assert_eq!((ended.len(), ended[0].uploaded_by), (1, 200));
    }

    #[test]
    fn a_person_who_gives_without_end_pushes_out_their_own_oldest_only() {
        let files = FormFiles::default();
        files.hold(file(6, "other", 1));
        for n in 0..=PER_PERSON {
            files.hold(file(5, &format!("f{n}"), 2));
        }
        assert_eq!(ended(&files, 3), ["f0"]);
        let bot = UserId(Uuid::from_u128(1));
        assert_eq!(files.given_to(bot, "other", 3).len(), 1);
    }
}
