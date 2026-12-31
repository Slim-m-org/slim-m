// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The one interface between reading Discord, or something in its shape, and filling a Space.

use futures_util::future::BoxFuture;
use serde_json::Value;

use crate::error::{End, ReadError};
use crate::files::FileStream;

type Answer<'a, T> = BoxFuture<'a, Result<T, ReadError>>;

/// Where a page of messages starts. Every page is newest first.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Cursor {
    Newest,
    Before(u64),
    After(u64),
}

pub struct ThreadPage {
    pub threads: Vec<Value>,
    pub has_more: bool,
}

/// Something that happened in the server, as Discord names it.
#[derive(Debug, Clone)]
pub struct Event {
    pub name: String,
    pub data: Value,
}

/// A server whose owner agreed. Every call answers [`ReadError::Ended`] once
/// that agreement is over, whatever ended it.
pub trait Source: Send + Sync + 'static {
    fn guild_id(&self) -> u64;
    fn ended(&self) -> Option<End>;
    /// Resolves when the agreement ends.
    fn end(&self) -> BoxFuture<'_, End>;
    /// Reads the server's owner anew and ends the agreement if it changed.
    fn confirm(&self) -> Answer<'_, ()>;

    /// Whether it can change while it is read, and has rights that can be missing. A file has neither.
    fn is_live(&self) -> bool {
        true
    }

    /// What stays behind before anything is copied: kind, subject, words and how many.
    fn findings(&self) -> Vec<(&'static str, &'static str, &'static str, i64)> {
        Vec::new()
    }

    /// Whether Discord's live line is cut. It carries `/move stop`, so a copy must not go on
    /// without it.
    fn is_silent(&self) -> bool;

    /// Whether messages come with their text now.
    fn reads_content(&self) -> Answer<'_, bool>;

    fn guild(&self) -> Answer<'_, Value>;
    /// The bot's own membership, with its roles.
    fn me(&self) -> Answer<'_, Value>;
    fn channels(&self) -> Answer<'_, Vec<Value>>;
    fn active_threads(&self) -> Answer<'_, Vec<Value>>;
    /// `before` is the archive time the last page ended on.
    fn archived_threads(
        &self,
        channel: u64,
        private: bool,
        before: Option<String>,
    ) -> Answer<'_, ThreadPage>;
    fn members(&self, after: u64) -> Answer<'_, Vec<Value>>;
    /// Up to a hundred people of a thread, those with a higher number than `after`.
    fn thread_members(&self, thread: u64, after: u64) -> Answer<'_, Vec<Value>>;
    fn bans(&self, after: u64) -> Answer<'_, Vec<Value>>;
    /// A list slim-m only keeps: `scheduled-events`, `soundboard-sounds` and so on.
    fn list(&self, name: &'static str) -> Answer<'_, Value>;

    /// Up to a hundred messages. `weight` is how much is left to read here, so
    /// that the largest channel never waits for a smaller one.
    fn page(&self, channel: u64, cursor: Cursor, weight: u64) -> Answer<'_, Vec<Value>>;
    fn message(&self, channel: u64, message: u64) -> Answer<'_, Value>;
    /// Pins newest first with the time each was pinned.
    fn pins(&self, channel: u64, before: Option<String>) -> Answer<'_, Value>;
    /// How many messages a channel and its threads hold from one id on and before another,
    /// if Discord will say. The answer runs about a minute late.
    fn count(&self, channel: u64, within: (Option<u64>, Option<u64>)) -> Answer<'_, Option<u64>>;
    fn file(&self, address: String) -> Answer<'_, FileStream>;
    /// New addresses for up to fifty files whose old ones ran out, of any server. An export has none.
    fn fresh_addresses(&self, _old: Vec<String>) -> Answer<'_, Vec<String>> {
        Box::pin(async { Ok(Vec::new()) })
    }
    /// A picture by its path in the file store, such as `emojis/12.png`.
    fn picture(&self, path: String) -> Answer<'_, FileStream>;

    fn events(&self) -> tokio::sync::broadcast::Receiver<std::sync::Arc<Event>>;
}
