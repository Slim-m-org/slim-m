// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! An export that was read, as something a Space is filled from. It never changes, needs no
//! rights, and ends only when whoever holds it lets it go.

use std::path::Path;
use std::sync::Arc;

use futures_util::FutureExt;
use futures_util::future::BoxFuture;
use serde_json::{Value, json};
use slimm_discord::ids::Snowflake;
use slimm_discord::inbound;
use slimm_discord::time::iso;
use slimm_discord_reader::{Cursor, End, Event, FileStream, Files, ReadError, Source, ThreadPage};
use sqlx::SqlitePool;
use tokio::sync::broadcast;

use crate::index::{self, column, from_column};
use crate::summary::Summary;

type Answer<'a, T> = BoxFuture<'a, Result<T, ReadError>>;
/// Number, channel, name, owner, messages, the newest of them, and whether one is pinned.
type ThreadRow = (i64, i64, String, Option<String>, i64, i64, bool);

const PAGE: i64 = 100;
const PEOPLE: i64 = 1000;
const AGENT: &str = concat!(
    "slim-m/",
    env!("CARGO_PKG_VERSION"),
    " (+https://github.com/Slim-m-org/slim-m)"
);

/// Where files and pictures may be fetched from; an address elsewhere is never followed.
#[derive(Debug, Clone)]
pub struct Origins(pub Vec<String>);

impl Default for Origins {
    fn default() -> Self {
        let known = ["https://files.slack.com", "https://avatars.slack-edge.com"];
        Self(known.map(str::to_owned).to_vec())
    }
}

pub struct SlackSource {
    pool: SqlitePool,
    guild: Value,
    number: Snowflake,
    summary: Summary,
    files: Files,
    /// Kept so that whoever listens for news hears nothing, instead of an end.
    events: broadcast::Sender<Arc<Event>>,
}

fn here(err: sqlx::Error) -> ReadError {
    ReadError::Unavailable(err.to_string())
}

fn parsed(bodies: Vec<String>) -> Vec<Value> {
    let bodies = bodies
        .iter()
        .filter_map(|body| serde_json::from_str(body).ok());
    bodies.collect()
}

impl SlackSource {
    /// `None` for an index that was not finished.
    pub async fn open(index: &Path, origins: &Origins) -> Result<Option<Self>, ReadError> {
        let Some(pool) = index::open(index).await.map_err(here)? else {
            return Ok(None);
        };
        let fact = async |name| {
            let known = index::fact(&pool, name).await.map_err(here)?;
            let known = known.and_then(|text| serde_json::from_str::<Value>(&text).ok());
            Ok::<_, ReadError>(known.unwrap_or(Value::Null))
        };
        let (guild, summary) = (fact("guild").await?, fact("summary").await?);
        let number = inbound::id(&guild["id"]).ok_or(ReadError::NotFound)?;
        Ok(Some(Self {
            number,
            guild,
            summary: Summary::from_json(&summary),
            files: Files::with_agent(&origins.0, AGENT)?,
            events: broadcast::channel(1).0,
            pool,
        }))
    }

    pub fn name(&self) -> &str {
        self.guild["name"].as_str().unwrap_or("")
    }

    pub fn summary(&self) -> &Summary {
        &self.summary
    }

    async fn threads(&self) -> sqlx::Result<Vec<Value>> {
        let rows: Vec<ThreadRow> = sqlx::query_as(
            "SELECT t.number, t.head, t.name, t.owner, p.count, p.newest,
                    EXISTS (SELECT 1 FROM pins WHERE place = t.number)
               FROM threads t JOIN places p ON p.place = t.number ORDER BY t.number",
        )
        .fetch_all(&self.pool)
        .await?;
        let read = |(number, head, name, owner, count, newest, has_pins): ThreadRow| {
            let mut thread = json!({
                "id": from_column(number),
                "type": 11,
                "name": name,
                "parent_id": from_column(head),
                "total_message_sent": count,
                "last_message_id": from_column(newest),
            });
            for (field, value) in [
                ("owner_id", owner.map(Value::from)),
                ("last_pin_timestamp", pinned(has_pins)),
            ] {
                if let Some(value) = value {
                    thread[field] = value;
                }
            }
            thread
        };
        Ok(rows.into_iter().map(read).collect())
    }

    async fn all_channels(&self) -> sqlx::Result<Vec<Value>> {
        let rows: Vec<(String, Option<i64>, bool)> = sqlx::query_as(
            "SELECT c.body, p.newest, EXISTS (SELECT 1 FROM pins WHERE place = c.number)
               FROM channels c LEFT JOIN places p ON p.place = c.number",
        )
        .fetch_all(&self.pool)
        .await?;
        let read = |(body, newest, has_pins): (String, Option<i64>, bool)| {
            let mut channel: Value = serde_json::from_str(&body).ok()?;
            channel["last_message_id"] = json!(newest.map(from_column));
            channel["last_pin_timestamp"] = pinned(has_pins).unwrap_or(Value::Null);
            Some(channel)
        };
        Ok(rows.into_iter().filter_map(read).collect())
    }

    async fn some(&self, channel: u64, cursor: Cursor) -> sqlx::Result<Vec<Value>> {
        let (is_after, from) = match cursor {
            Cursor::Newest => (false, i64::MAX),
            Cursor::Before(number) => (false, number as i64),
            // Asked for the very first ones, which can be from before Discord's first number.
            Cursor::After(0) => (true, i64::MIN),
            Cursor::After(number) => (true, number as i64),
        };
        let select = "SELECT m.number, m.body, t.number FROM messages m
                        LEFT JOIN threads t ON t.first = m.number AND t.head = m.place
                             AND EXISTS (SELECT 1 FROM places WHERE place = t.number)
                       WHERE m.place = ?";
        let sql = match is_after {
            true => format!("{select} AND m.number > ? ORDER BY m.number LIMIT ?"),
            false => format!("{select} AND m.number < ? ORDER BY m.number DESC LIMIT ?"),
        };
        let mut rows: Vec<(i64, String, Option<i64>)> = sqlx::query_as(sqlx::AssertSqlSafe(sql))
            .bind(channel as i64)
            .bind(from)
            .bind(PAGE)
            .fetch_all(&self.pool)
            .await?;
        if is_after {
            rows.reverse();
        }
        Ok(index::whole(rows))
    }

    async fn one(&self, message: u64) -> Result<Value, ReadError> {
        let row: Option<String> = sqlx::query_scalar("SELECT body FROM messages WHERE number = ?")
            .bind(message as i64)
            .fetch_optional(&self.pool)
            .await
            .map_err(here)?;
        let row = row.ok_or(ReadError::NotFound)?;
        let mut found = index::whole(vec![(message as i64, row, None)]);
        found.pop().ok_or(ReadError::NotFound)
    }

    /// A file. To a key that ran out Slack shows the page for signing in instead.
    async fn stored(&self, address: &str) -> Result<FileStream, ReadError> {
        let whole = index::whole_link(&self.pool, address).await.map_err(here)?;
        let stream = self.files.open(&whole).await?;
        let path = address
            .split(['?', '#'])
            .next()
            .unwrap_or("")
            .to_lowercase();
        let is_page = stream
            .kind
            .as_deref()
            .is_some_and(|kind| kind.starts_with("text/html"));
        match is_page && !path.ends_with(".html") && !path.ends_with(".htm") {
            true => Err(ReadError::Forbidden),
            false => Ok(stream),
        }
    }

    /// The picture of whoever a path such as `avatars/5/7.png?size=256` is about.
    async fn face(&self, path: &str) -> Result<FileStream, ReadError> {
        let number = path
            .strip_prefix("avatars/")
            .and_then(|rest| rest.split('/').next());
        let number = number
            .and_then(Snowflake::parse)
            .ok_or(ReadError::NotFound)?;
        let address: Option<Option<String>> =
            sqlx::query_scalar("SELECT picture FROM people WHERE number = ?")
                .bind(column(number))
                .fetch_optional(&self.pool)
                .await
                .map_err(here)?;
        self.stored(&address.flatten().ok_or(ReadError::NotFound)?)
            .await
    }
}

/// The copy asks for pins only where a time stands; which one it is says nothing here.
fn pinned(has_pins: bool) -> Option<Value> {
    has_pins.then(|| json!(iso(0)))
}

fn nothing<T: Default + Send + 'static>() -> Answer<'static, T> {
    std::future::ready(Ok(T::default())).boxed()
}

impl Source for SlackSource {
    fn guild_id(&self) -> u64 {
        self.number.0
    }

    fn ended(&self) -> Option<End> {
        None
    }

    fn end(&self) -> BoxFuture<'_, End> {
        std::future::pending().boxed()
    }

    fn confirm(&self) -> Answer<'_, ()> {
        nothing()
    }

    fn is_live(&self) -> bool {
        false
    }

    fn findings(&self) -> Vec<(&'static str, &'static str, &'static str, i64)> {
        self.summary.findings()
    }

    fn is_silent(&self) -> bool {
        false
    }

    fn reads_content(&self) -> Answer<'_, bool> {
        std::future::ready(Ok(true)).boxed()
    }

    fn guild(&self) -> Answer<'_, Value> {
        std::future::ready(Ok(self.guild.clone())).boxed()
    }

    fn me(&self) -> Answer<'_, Value> {
        std::future::ready(Err(ReadError::NotFound)).boxed()
    }

    fn channels(&self) -> Answer<'_, Vec<Value>> {
        async { self.all_channels().await.map_err(here) }.boxed()
    }

    fn active_threads(&self) -> Answer<'_, Vec<Value>> {
        async { self.threads().await.map_err(here) }.boxed()
    }

    fn archived_threads(&self, _: u64, _: bool, _: Option<String>) -> Answer<'_, ThreadPage> {
        let none = ThreadPage {
            threads: Vec::new(),
            has_more: false,
        };
        std::future::ready(Ok(none)).boxed()
    }

    fn members(&self, after: u64) -> Answer<'_, Vec<Value>> {
        async move {
            let sql = "SELECT member FROM people WHERE number > ? ORDER BY number LIMIT ?";
            let found = sqlx::query_scalar(sql).bind(after as i64).bind(PEOPLE);
            found.fetch_all(&self.pool).await.map(parsed).map_err(here)
        }
        .boxed()
    }

    fn thread_members(&self, _: u64, _: u64) -> Answer<'_, Vec<Value>> {
        nothing()
    }

    fn bans(&self, _: u64) -> Answer<'_, Vec<Value>> {
        nothing()
    }

    fn list(&self, _: &'static str) -> Answer<'_, Value> {
        std::future::ready(Err(ReadError::NotFound)).boxed()
    }

    fn page(&self, channel: u64, cursor: Cursor, _: u64) -> Answer<'_, Vec<Value>> {
        async move { self.some(channel, cursor).await.map_err(here) }.boxed()
    }

    fn message(&self, _: u64, message: u64) -> Answer<'_, Value> {
        self.one(message).boxed()
    }

    fn pins(&self, channel: u64, _: Option<String>) -> Answer<'_, Value> {
        async move {
            let found: Vec<(i64, i64)> =
                sqlx::query_as("SELECT number, at FROM pins WHERE place = ? ORDER BY at DESC")
                    .bind(channel as i64)
                    .fetch_all(&self.pool)
                    .await
                    .map_err(here)?;
            let items = found.into_iter().map(|(number, at)| {
                json!({ "pinned_at": iso(at), "message": { "id": from_column(number) } })
            });
            Ok(json!({ "items": items.collect::<Vec<_>>(), "has_more": false }))
        }
        .boxed()
    }

    fn count(
        &self,
        channel: u64,
        (from, before): (Option<u64>, Option<u64>),
    ) -> Answer<'_, Option<u64>> {
        async move {
            let sql = "SELECT COUNT(*) FROM messages WHERE head = ? AND number >= ? AND number < ?";
            let count: i64 = sqlx::query_scalar(sql)
                .bind(channel as i64)
                .bind(from.map_or(i64::MIN, |from| from as i64))
                .bind(before.map_or(i64::MAX, |before| before as i64))
                .fetch_one(&self.pool)
                .await
                .map_err(here)?;
            Ok(Some(count as u64))
        }
        .boxed()
    }

    fn file(&self, address: String) -> Answer<'_, FileStream> {
        async move { self.stored(&address).await }.boxed()
    }

    fn picture(&self, path: String) -> Answer<'_, FileStream> {
        async move { self.face(&path).await }.boxed()
    }

    fn events(&self) -> broadcast::Receiver<Arc<Event>> {
        self.events.subscribe()
    }
}
