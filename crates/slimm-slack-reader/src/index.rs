// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What was read, in a file beside the export: any page of any channel is found there without
//! unpacking anything again, and none of it has to fit into memory.

use std::collections::HashMap;
use std::path::PathBuf;

use serde_json::{Value, json};
use slimm_discord::ids::Snowflake;
use sqlx::sqlite::{SqliteConnectOptions, SqliteJournalMode, SqlitePoolOptions, SqliteSynchronous};
use sqlx::{QueryBuilder, Row, SqliteConnection, SqlitePool};

use crate::held;
use crate::message::{Link, Said};
use crate::numbers::{self, MOMENT, STEP};
use crate::zip::Entry;

const TABLES: &str = "
CREATE TABLE facts (name TEXT PRIMARY KEY, value TEXT NOT NULL) STRICT, WITHOUT ROWID;
CREATE TABLE days (id INTEGER PRIMARY KEY, folder TEXT NOT NULL, day TEXT NOT NULL, offset INTEGER NOT NULL,
    packed INTEGER NOT NULL, size INTEGER NOT NULL, is_deflated INTEGER NOT NULL, crc INTEGER NOT NULL) STRICT;
CREATE TABLE people (number INTEGER PRIMARY KEY, member TEXT NOT NULL, picture TEXT) STRICT;
CREATE TABLE channels (number INTEGER PRIMARY KEY, body TEXT NOT NULL) STRICT;
CREATE TABLE threads (number INTEGER PRIMARY KEY, head INTEGER NOT NULL, ts TEXT NOT NULL, name TEXT NOT NULL,
    owner TEXT, first INTEGER, UNIQUE (head, ts)) STRICT;
CREATE TABLE messages (number INTEGER PRIMARY KEY, place INTEGER NOT NULL, head INTEGER NOT NULL, body TEXT NOT NULL) STRICT;
CREATE TABLE held (is_thread INTEGER NOT NULL, number INTEGER NOT NULL, head INTEGER NOT NULL,
    PRIMARY KEY (is_thread, number, head)) STRICT, WITHOUT ROWID;
CREATE TABLE pins (place INTEGER NOT NULL, number INTEGER NOT NULL, at INTEGER NOT NULL, PRIMARY KEY (place, number)) STRICT, WITHOUT ROWID;
CREATE TABLE places (place INTEGER PRIMARY KEY, count INTEGER NOT NULL, newest INTEGER NOT NULL) STRICT;
CREATE TABLE links (address TEXT PRIMARY KEY, whole TEXT NOT NULL) STRICT, WITHOUT ROWID;";
const AFTERWARDS: &str = "
DROP TABLE held;
CREATE INDEX messages_place ON messages (place, number);
CREATE INDEX messages_head ON messages (head, number);
CREATE INDEX threads_first ON threads (first);
INSERT INTO places SELECT place, COUNT(*), MAX(number) FROM messages GROUP BY place;
DROP TABLE days;";
const READY: &str = "ready";
/// Four values each.
const ROWS: usize = 200;
/// How many threads of a channel are remembered; the others are looked up.
const THREADS_KNOWN: usize = 20_000;

pub fn column(id: Snowflake) -> i64 {
    id.0 as i64
}

pub fn from_column(id: i64) -> Snowflake {
    Snowflake(id as u64)
}

/// Where an index lies.
#[derive(Debug, Clone)]
pub struct IndexPlace {
    pub path: PathBuf,
    /// The file layer of SQLite to open it with, if not the process's default.
    pub layer: Option<&'static str>,
}

impl IndexPlace {
    pub fn at(path: impl Into<PathBuf>) -> Self {
        Self {
            path: path.into(),
            layer: None,
        }
    }

    fn options(&self) -> SqliteConnectOptions {
        let options = SqliteConnectOptions::new().filename(&self.path);
        match self.layer {
            Some(layer) => options.vfs(layer),
            None => options,
        }
    }
}

/// An empty one, written without care for a power cut: after one it is made again.
pub async fn create(place: &IndexPlace) -> sqlx::Result<SqlitePool> {
    let options = place
        .options()
        .create_if_missing(true)
        .journal_mode(SqliteJournalMode::Off)
        .synchronous(SqliteSynchronous::Off)
        .pragma("cache_size", "-16000")
        .pragma("temp_store", "FILE");
    let pool = SqlitePoolOptions::new().max_connections(1);
    let pool = pool.connect_with(options).await?;
    sqlx::raw_sql(TABLES).execute(&pool).await?;
    Ok(pool)
}

/// One that was finished; `None` for one that was not.
pub async fn open(place: &IndexPlace) -> sqlx::Result<Option<SqlitePool>> {
    let options = place
        .options()
        .read_only(true)
        .immutable(true)
        .pragma("cache_size", "-4000");
    let pool = SqlitePoolOptions::new().max_connections(4);
    let pool = pool.connect_with(options).await?;
    Ok(fact(&pool, READY).await?.map(|_| pool))
}

pub async fn fact(pool: &SqlitePool, name: &str) -> sqlx::Result<Option<String>> {
    let known = sqlx::query_scalar("SELECT value FROM facts WHERE name = ?");
    known.bind(name).fetch_optional(pool).await
}

pub async fn set_fact(pool: &SqlitePool, name: &str, value: &str) -> sqlx::Result<()> {
    let known = sqlx::query("INSERT OR REPLACE INTO facts (name, value) VALUES (?, ?)");
    known.bind(name).bind(value).execute(pool).await.map(drop)
}

/// What can only be made once everything is in, and the word that it is.
pub async fn finish(pool: &SqlitePool) -> sqlx::Result<()> {
    sqlx::raw_sql(AFTERWARDS).execute(pool).await?;
    set_fact(pool, READY, "1").await
}

/// A file of one day, by its folder.
pub struct Day {
    pub folder: String,
    pub day: String,
    pub entry: Entry,
}

pub async fn add_days(pool: &SqlitePool, days: &[Day]) -> sqlx::Result<()> {
    let mut tx = pool.begin().await?;
    for Day { folder, day, entry } in days {
        sqlx::query("INSERT INTO days (folder, day, offset, packed, size, is_deflated, crc) VALUES (?, ?, ?, ?, ?, ?, ?)")
            .bind(folder)
            .bind(day)
            .bind(entry.offset as i64)
            .bind(entry.packed as i64)
            .bind(entry.size as i64)
            .bind(entry.is_deflated)
            .bind(i64::from(entry.crc))
            .execute(&mut *tx)
            .await?;
    }
    tx.commit().await
}

pub async fn index_days(pool: &SqlitePool) -> sqlx::Result<()> {
    let sql = "CREATE INDEX days_folder ON days (folder, day, id)";
    sqlx::query(sql).execute(pool).await.map(drop)
}

/// The next days of a folder after `after`, oldest first.
pub async fn days_of(
    pool: &SqlitePool,
    folder: &str,
    after: &(String, i64),
    most: i64,
) -> sqlx::Result<Vec<((String, i64), Entry)>> {
    let rows = sqlx::query(
        "SELECT * FROM days WHERE folder = ? AND (day, id) > (?, ?) ORDER BY day, id LIMIT ?",
    )
    .bind(folder)
    .bind(&after.0)
    .bind(after.1)
    .bind(most)
    .fetch_all(pool)
    .await?;
    let read = |row: sqlx::sqlite::SqliteRow| {
        let number = |name: &str| row.try_get::<i64, _>(name).map(|n| n as u64);
        let entry = Entry {
            name: String::new(),
            offset: number("offset")?,
            packed: number("packed")?,
            size: number("size")?,
            is_deflated: row.try_get("is_deflated")?,
            crc: number("crc")? as u32,
        };
        Ok(((row.try_get("day")?, row.try_get("id")?), entry))
    };
    rows.into_iter().map(read).collect()
}

/// Writes the messages of one channel after another.
pub struct Writer<'a> {
    pool: &'a SqlitePool,
    channel: &'a str,
    head: Snowflake,
    /// Threads of this channel by the time of their first message.
    threads: HashMap<String, Snowflake>,
    pub written: u64,
}

impl<'a> Writer<'a> {
    pub fn new(pool: &'a SqlitePool, channel: &'a str, head: Snowflake) -> Self {
        Self {
            pool,
            channel,
            head,
            threads: HashMap::new(),
            written: 0,
        }
    }

    pub async fn add(&mut self, messages: Vec<Said>, links: &[Link]) -> sqlx::Result<()> {
        let mut tx = self.pool.begin().await?;
        for Link { address, whole } in links {
            sqlx::query("INSERT OR REPLACE INTO links (address, whole) VALUES (?, ?)")
                .bind(address)
                .bind(whole)
                .execute(&mut *tx)
                .await?;
        }
        for some in messages.chunks(ROWS) {
            self.some(&mut tx, some).await?;
        }
        tx.commit().await
    }

    async fn some(&mut self, conn: &mut SqliteConnection, messages: &[Said]) -> sqlx::Result<()> {
        // Before the answers of the same page, which would name the thread after nothing.
        for said in messages.iter().filter(|said| said.title.is_some()) {
            self.thread_begins(conn, said).await?;
        }
        let wanted: Vec<_> = messages.iter().map(|said| column(said.number)).collect();
        let numbers = held::settle(conn, (self.head, false), &wanted).await?;
        let mut rows = Vec::with_capacity(messages.len());
        for (said, number) in messages.iter().zip(numbers) {
            let place = match &said.thread {
                Some(ts) => self.thread(conn, ts).await?,
                None => self.head,
            };
            let body = Value::Object(said.body.clone()).to_string();
            rows.push((number, column(place), body));
        }
        let mut query = QueryBuilder::new("INSERT INTO messages (number, place, head, body) ");
        query.push_values(&rows, |mut row, (number, place, body)| {
            row.push_bind(number)
                .push_bind(place)
                .push_bind(column(self.head))
                .push_bind(body);
        });
        query.push(" ON CONFLICT DO NOTHING RETURNING number");
        let added: Vec<i64> = query.build_query_scalar().fetch_all(&mut *conn).await?;
        self.written += added.len() as u64;
        if added.len() < rows.len() {
            let added: std::collections::HashSet<i64> = added.into_iter().collect();
            for row in rows.iter_mut().filter(|row| !added.contains(&row.0)) {
                row.0 = self.elsewhere(conn, row).await?;
            }
        }
        for (said, (number, place, _)) in messages.iter().zip(&rows) {
            if let (Some(_), Some(ts)) = (&said.title, &said.ts) {
                sqlx::query("UPDATE threads SET first = ? WHERE head = ? AND ts = ?")
                    .bind(number)
                    .bind(column(self.head))
                    .bind(ts)
                    .execute(&mut *conn)
                    .await?;
            }
            if said.is_pinned {
                self.pin(conn, (*place, *number), said.number.unix_ms() as i64)
                    .await?;
            }
        }
        Ok(())
    }

    /// Finds a free number for a message whose own another channel has, and returns it; the same
    /// message once more has one.
    async fn elsewhere(
        &mut self,
        conn: &mut SqliteConnection,
        (wanted, place, body): &(i64, i64, String),
    ) -> sqlx::Result<i64> {
        let mut number = *wanted;
        loop {
            let holder: Option<i64> = sqlx::query_scalar(
                "SELECT head FROM messages WHERE number = ?1
                  UNION ALL SELECT head FROM held WHERE is_thread = 0 AND number = ?1 AND head != ?2 LIMIT 1",
            )
            .bind(number)
            .bind(column(self.head))
            .fetch_optional(&mut *conn)
            .await?;
            match holder {
                Some(head) if head == column(self.head) => return Ok(number),
                Some(_) => number += STEP as i64,
                None => break,
            }
        }
        sqlx::query("INSERT INTO messages (number, place, head, body) VALUES (?, ?, ?, ?)")
            .bind(number)
            .bind(place)
            .bind(column(self.head))
            .bind(body)
            .execute(conn)
            .await?;
        self.written += 1;
        Ok(number)
    }

    async fn thread_begins(
        &mut self,
        conn: &mut SqliteConnection,
        said: &Said,
    ) -> sqlx::Result<()> {
        let Some(ts) = &said.ts else { return Ok(()) };
        let number = self.thread(conn, ts).await?;
        let title = said.title.as_deref().filter(|title| !title.is_empty());
        let owner = said.body["author"]["id"].as_str();
        sqlx::query("UPDATE threads SET name = COALESCE(?, name), owner = ? WHERE number = ?")
            .bind(title)
            .bind(owner)
            .bind(column(number))
            .execute(conn)
            .await
            .map(drop)
    }

    /// The number of the thread that began at `ts`, made at its first mention.
    async fn thread(&mut self, conn: &mut SqliteConnection, ts: &str) -> sqlx::Result<Snowflake> {
        if let Some(number) = self.threads.get(ts) {
            return Ok(*number);
        }
        let known: Option<i64> =
            sqlx::query_scalar("SELECT number FROM threads WHERE head = ? AND ts = ?")
                .bind(column(self.head))
                .bind(ts)
                .fetch_optional(&mut *conn)
                .await?;
        let number = match known {
            Some(number) => number,
            None => self.new_thread(conn, ts).await?,
        };
        if self.threads.len() >= THREADS_KNOWN {
            self.threads.clear();
        }
        self.threads.insert(ts.to_owned(), from_column(number));
        Ok(from_column(number))
    }

    async fn new_thread(&self, conn: &mut SqliteConnection, ts: &str) -> sqlx::Result<i64> {
        let wanted = column(numbers::message(self.channel, ts).unwrap_or_default());
        let settled = held::settle(conn, (self.head, true), &[wanted]).await?;
        let mut number = settled.first().copied().unwrap_or(wanted);
        loop {
            let made = sqlx::query(
                "INSERT INTO threads (number, head, ts, name) SELECT ?1, ?2, ?3, 'Thread'
                  WHERE NOT EXISTS (SELECT 1 FROM channels WHERE number = ?1)
                    AND NOT EXISTS (SELECT 1 FROM held WHERE is_thread = 1 AND number = ?1 AND head != ?2) ON CONFLICT DO NOTHING",
            )
            .bind(number)
            .bind(column(self.head))
            .bind(ts)
            .execute(&mut *conn)
            .await?;
            if made.rows_affected() == 1 {
                return Ok(number);
            }
            number += STEP as i64;
        }
    }

    async fn pin(
        &self,
        conn: &mut SqliteConnection,
        (place, number): (i64, i64),
        at: i64,
    ) -> sqlx::Result<()> {
        sqlx::query("INSERT INTO pins (place, number, at) VALUES (?, ?, ?) ON CONFLICT DO NOTHING")
            .bind(place)
            .bind(number)
            .bind(at)
            .execute(conn)
            .await
            .map(drop)
    }

    /// The channel's own list of pins, which says when each was made.
    pub async fn pins(&self, pins: &[(String, i64)]) -> sqlx::Result<()> {
        let mut tx = self.pool.begin().await?;
        for (ts, at) in pins {
            let Some(number) = numbers::message(self.channel, ts) else {
                continue;
            };
            // It may have had to give way to another channel's message of the same moment.
            sqlx::query(sqlx::AssertSqlSafe(format!(
                "INSERT INTO pins (place, number, at) SELECT place, number, ?1 FROM messages
                  WHERE number BETWEEN (?2 & ~{MOMENT}) AND (?2 | {MOMENT}) AND (number & 1) = 0 AND head = ?3
                 ON CONFLICT DO UPDATE SET at = excluded.at",
            )))
            .bind(at)
            .bind(column(number))
            .bind(column(self.head))
            .execute(&mut *tx)
            .await?;
        }
        tx.commit().await
    }
}

/// The whole of an address that a message shows without its key; as it is when it had none.
pub async fn whole_link(pool: &SqlitePool, address: &str) -> sqlx::Result<String> {
    let known = sqlx::query_scalar("SELECT whole FROM links WHERE address = ?");
    let known: Option<String> = known.bind(address).fetch_optional(pool).await?;
    Ok(known.unwrap_or_else(|| address.to_owned()))
}

/// Messages as rows hold them, each with its number and the thread that hangs off it.
pub fn whole(rows: Vec<(i64, String, Option<i64>)>) -> Vec<Value> {
    let whole = rows.into_iter().filter_map(|(number, body, thread)| {
        let mut body: Value = serde_json::from_str(&body).ok()?;
        body["id"] = json!(from_column(number));
        if let Some(thread) = thread {
            body["thread"] = json!({ "id": from_column(thread) });
        }
        Some(body)
    });
    whole.collect()
}
