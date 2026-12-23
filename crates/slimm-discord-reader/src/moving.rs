// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Reading one server under its owner's agreement.

use std::sync::Arc;

use futures_util::future::BoxFuture;
use serde_json::Value;
use tokio::sync::{broadcast, watch};

use crate::consent::Agreement;
use crate::error::{End, ReadError};
use crate::fair::Lane;
use crate::files::FileStream;
use crate::reader::Reader;
use crate::source::{Cursor, Event, Source, ThreadPage};

/// Lists come before any page of messages.
const LISTS: u64 = u64::MAX - 1;

pub struct Move {
    reader: Arc<Reader>,
    guild: u64,
    owner: u64,
    end: watch::Receiver<Option<End>>,
}

impl Move {
    pub fn new(
        reader: Arc<Reader>,
        agreement: &Agreement,
        end: watch::Receiver<Option<End>>,
    ) -> Self {
        Self {
            reader,
            guild: agreement.guild,
            owner: agreement.owner,
            end,
        }
    }

    fn going(&self) -> Result<(), ReadError> {
        self.ended()
            .map_or(Ok(()), |end| Err(ReadError::Ended(end)))
    }

    /// Reads unless the agreement is over, and throws away what came back after it ended.
    async fn get(&self, weight: u64, path: String) -> Result<Value, ReadError> {
        self.going()?;
        let lane = Lane {
            moving: self.guild,
            weight,
        };
        let mut end = self.end.clone();
        let read = tokio::select! {
            read = self.reader.http.get(lane, &path) => read,
            _ = end.wait_for(Option::is_some) => Err(ReadError::NotFound),
        };
        self.going()?;
        read
    }

    async fn rows(&self, weight: u64, path: String) -> Result<Vec<Value>, ReadError> {
        match self.get(weight, path).await? {
            Value::Array(rows) => Ok(rows),
            _ => Err(ReadError::Unavailable("a list was expected".to_owned())),
        }
    }
}

fn rows_of(value: &mut Value, name: &str) -> Vec<Value> {
    match value[name].take() {
        Value::Array(rows) => rows,
        _ => Vec::new(),
    }
}

/// `before` as a query part; a timestamp holds a `+`, which a query reads as a space.
fn before(at: Option<String>) -> String {
    at.map_or_else(String::new, |at| {
        format!("&before={}", at.replace('+', "%2B"))
    })
}

impl Source for Move {
    fn guild_id(&self) -> u64 {
        self.guild
    }

    fn ended(&self) -> Option<End> {
        *self.end.borrow()
    }

    fn end(&self) -> BoxFuture<'_, End> {
        Box::pin(async move {
            let mut end = self.end.clone();
            let ended = end
                .wait_for(Option::is_some)
                .await
                .ok()
                .and_then(|end| *end);
            match ended {
                Some(end) => end,
                None => std::future::pending().await,
            }
        })
    }

    fn is_silent(&self) -> bool {
        self.reader.is_silent()
    }

    fn confirm(&self) -> BoxFuture<'_, Result<(), ReadError>> {
        Box::pin(async move {
            self.going()?;
            match self.reader.owner_now(self.guild).await {
                Ok((owner, _)) if owner == self.owner => {}
                Ok((owner, _)) => self.reader.consents.owner_is(self.guild, owner),
                Err(ReadError::NotFound | ReadError::Forbidden) => {
                    self.reader.consents.end(self.guild, End::BotRemoved);
                }
                Err(err) => return Err(err),
            }
            self.going()
        })
    }

    fn reads_content(&self) -> BoxFuture<'_, Result<bool, ReadError>> {
        Box::pin(self.reader.reads_content_now())
    }

    fn guild(&self) -> BoxFuture<'_, Result<Value, ReadError>> {
        Box::pin(self.get(LISTS, format!("/guilds/{}?with_counts=true", self.guild)))
    }

    fn me(&self) -> BoxFuture<'_, Result<Value, ReadError>> {
        let me = self.reader.bot().id;
        Box::pin(self.get(LISTS, format!("/guilds/{}/members/{me}", self.guild)))
    }

    fn channels(&self) -> BoxFuture<'_, Result<Vec<Value>, ReadError>> {
        Box::pin(self.rows(LISTS, format!("/guilds/{}/channels", self.guild)))
    }

    fn active_threads(&self) -> BoxFuture<'_, Result<Vec<Value>, ReadError>> {
        Box::pin(async move {
            let mut answer = self
                .get(LISTS, format!("/guilds/{}/threads/active", self.guild))
                .await?;
            Ok(rows_of(&mut answer, "threads"))
        })
    }

    fn archived_threads(
        &self,
        channel: u64,
        private: bool,
        until: Option<String>,
    ) -> BoxFuture<'_, Result<ThreadPage, ReadError>> {
        let which = if private { "private" } else { "public" };
        let path = format!(
            "/channels/{channel}/threads/archived/{which}?limit=100{}",
            before(until)
        );
        Box::pin(async move {
            let mut answer = self.get(LISTS, path).await?;
            Ok(ThreadPage {
                threads: rows_of(&mut answer, "threads"),
                has_more: answer["has_more"].as_bool().unwrap_or(false),
            })
        })
    }

    fn members(&self, after: u64) -> BoxFuture<'_, Result<Vec<Value>, ReadError>> {
        Box::pin(self.rows(
            LISTS,
            format!("/guilds/{}/members?limit=1000&after={after}", self.guild),
        ))
    }

    fn thread_members(
        &self,
        thread: u64,
        after: u64,
    ) -> BoxFuture<'_, Result<Vec<Value>, ReadError>> {
        // Only with the members beside them does Discord hand them out in pages.
        Box::pin(self.rows(
            LISTS,
            format!("/channels/{thread}/thread-members?with_member=true&limit=100&after={after}"),
        ))
    }

    fn bans(&self, after: u64) -> BoxFuture<'_, Result<Vec<Value>, ReadError>> {
        Box::pin(self.rows(
            LISTS,
            format!("/guilds/{}/bans?limit=1000&after={after}", self.guild),
        ))
    }

    fn list(&self, name: &'static str) -> BoxFuture<'_, Result<Value, ReadError>> {
        Box::pin(self.get(LISTS, format!("/guilds/{}/{name}", self.guild)))
    }

    fn page(
        &self,
        channel: u64,
        cursor: Cursor,
        weight: u64,
    ) -> BoxFuture<'_, Result<Vec<Value>, ReadError>> {
        let from = match cursor {
            Cursor::Newest => String::new(),
            Cursor::Before(id) => format!("&before={id}"),
            Cursor::After(id) => format!("&after={id}"),
        };
        Box::pin(self.rows(
            weight.min(LISTS - 1),
            format!("/channels/{channel}/messages?limit=100{from}"),
        ))
    }

    fn message(&self, channel: u64, message: u64) -> BoxFuture<'_, Result<Value, ReadError>> {
        Box::pin(self.get(0, format!("/channels/{channel}/messages/{message}")))
    }

    fn pins(&self, channel: u64, until: Option<String>) -> BoxFuture<'_, Result<Value, ReadError>> {
        Box::pin(self.get(
            0,
            format!(
                "/channels/{channel}/messages/pins?limit=50{}",
                before(until)
            ),
        ))
    }

    fn count(
        &self,
        channel: u64,
        (from, before): (Option<u64>, Option<u64>),
    ) -> BoxFuture<'_, Result<Option<u64>, ReadError>> {
        // Both bounds leave out the id they name.
        let from = from.map_or_else(String::new, |id| {
            format!("&min_id={}", id.saturating_sub(1))
        });
        let before = before.map_or_else(String::new, |id| format!("&max_id={id}"));
        let path = format!(
            "/guilds/{}/messages/search?channel_id={channel}&limit=1&include_nsfw=true{from}{before}",
            self.guild
        );
        Box::pin(async move { Ok(self.get(LISTS, path).await?["total_results"].as_u64()) })
    }

    fn file(&self, address: String) -> BoxFuture<'_, Result<FileStream, ReadError>> {
        Box::pin(async move {
            self.going()?;
            self.reader.files.open(&address).await
        })
    }

    fn picture(&self, path: String) -> BoxFuture<'_, Result<FileStream, ReadError>> {
        let cdn = self.reader.config.cdn.trim_end_matches('/');
        self.file(format!("{cdn}/{path}"))
    }

    fn events(&self) -> broadcast::Receiver<Arc<Event>> {
        self.reader.events.subscribe()
    }
}
