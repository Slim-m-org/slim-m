// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The keys this server got for itself from push relays, and when it may ask for the next one.
//!
//! A row that the data key does not open counts as no key: the server simply asks for a new one,
//! so these rows are not among those that keep a server from starting on the wrong data key.

use sqlx::SqliteConnection;

use crate::data_key::DataKey;
use crate::store::Store;

/// Where this server stands with one relay. Not `Debug`, so the key cannot reach a log.
#[derive(Default)]
pub(crate) struct RelayKeyRow {
    pub(crate) key: Option<String>,
    pub(crate) tries: u32,
    /// A key is stored and the data key does not open it.
    pub(crate) is_lost: bool,
    next_try_at: i64,
}

impl RelayKeyRow {
    /// How long until the relay may be asked for a key again.
    pub(crate) fn wait_ms(&self, now: i64) -> i64 {
        match self.next_try_at - now {
            // The day it waits for protects a key that is gone.
            _ if self.is_lost && self.tries == 0 => 0,
            wait if wait > Store::LONGEST_RELAY_WAIT_MS + CLOCK_SLACK_MS => 0,
            wait => wait.max(0),
        }
    }
}

/// How far a clock may be set back before a planned try counts as written under a wrong one.
const CLOCK_SLACK_MS: i64 = 60 * 60 * 1000;

fn context(relay_url: &str) -> String {
    format!("push relay key {relay_url}")
}

/// Seals every key again under `new`. One that `old` does not open stays, and counts as none.
pub(crate) async fn reseal_relay_keys(
    conn: &mut SqliteConnection,
    old: &DataKey,
    new: &DataKey,
) -> anyhow::Result<()> {
    let rows: Vec<(String, String)> = sqlx::query_as(
        "SELECT relay_url, sealed_key FROM push_relay_keys WHERE sealed_key IS NOT NULL",
    )
    .fetch_all(&mut *conn)
    .await?;
    for (relay_url, sealed) in rows {
        let context = context(&relay_url);
        let Ok(key) = old.open(&context, &sealed) else {
            continue;
        };
        sqlx::query("UPDATE push_relay_keys SET sealed_key = ? WHERE relay_url = ?")
            .bind(new.seal(&context, &key)?)
            .bind(&relay_url)
            .execute(&mut *conn)
            .await?;
    }
    Ok(())
}

impl Store {
    /// The longest a next try is ever planned ahead.
    pub(crate) const LONGEST_RELAY_WAIT_MS: i64 = 24 * 60 * 60 * 1000;

    pub(crate) async fn relay_key(&self, relay_url: &str) -> anyhow::Result<RelayKeyRow> {
        let row: Option<(Option<String>, i64, i64)> = sqlx::query_as(
            "SELECT sealed_key, tries, next_try_at FROM push_relay_keys WHERE relay_url = ?",
        )
        .bind(relay_url)
        .fetch_optional(&self.pool)
        .await?;
        let Some((sealed, tries, next_try_at)) = row else {
            return Ok(RelayKeyRow::default());
        };
        let is_stored = sealed.is_some();
        let key = sealed.and_then(|sealed| {
            let opened = self.data_key.open(&context(relay_url), &sealed);
            opened
                .inspect_err(|_| tracing::warn!("push: the data key does not open the relay key"))
                .ok()
        });
        Ok(RelayKeyRow {
            is_lost: is_stored && key.is_none(),
            key,
            tries: u32::try_from(tries).unwrap_or(u32::MAX),
            next_try_at,
        })
    }

    /// Takes the try that is due and plans the one after it, before the relay is asked: a server
    /// that dies while asking still keeps to the pauses. False when no try is due; the first one
    /// for a key that `is_lost` is.
    pub(crate) async fn begin_relay_try(
        &self,
        (relay_url, is_lost): (&str, bool),
        now: i64,
        next_try_at: i64,
    ) -> anyhow::Result<bool> {
        let taken = sqlx::query(
            "INSERT INTO push_relay_keys (relay_url, tries, next_try_at) VALUES (?1, 1, ?3)
             ON CONFLICT (relay_url) DO UPDATE SET tries = tries + 1, next_try_at = excluded.next_try_at
             WHERE next_try_at <= ?2 OR next_try_at > ?2 + ?4 OR (?5 AND tries = 0)",
        )
        .bind(relay_url)
        .bind(now)
        .bind(next_try_at)
        .bind(Self::LONGEST_RELAY_WAIT_MS + CLOCK_SLACK_MS)
        .bind(is_lost)
        .execute(&self.writer)
        .await?;
        Ok(taken.rows_affected() > 0)
    }

    pub(crate) async fn postpone_relay_try(
        &self,
        relay_url: &str,
        next_try_at: i64,
    ) -> anyhow::Result<()> {
        sqlx::query("UPDATE push_relay_keys SET next_try_at = ? WHERE relay_url = ?")
            .bind(next_try_at)
            .bind(relay_url)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Keeps `key`, and lets a day pass before the relay is asked for another one. After a key that
    /// `was_lost` that holds even if this one is lost too: the data key may change on every start.
    pub(crate) async fn keep_relay_key(
        &self,
        (relay_url, was_lost): (&str, bool),
        key: &str,
        now: i64,
    ) -> anyhow::Result<()> {
        let sealed = self.data_key.seal(&context(relay_url), key)?;
        sqlx::query(
            "INSERT INTO push_relay_keys (relay_url, sealed_key, next_try_at, tries) VALUES (?1, ?2, ?3, ?4)
             ON CONFLICT (relay_url) DO UPDATE
             SET sealed_key = excluded.sealed_key, tries = excluded.tries, next_try_at = excluded.next_try_at",
        )
        .bind(relay_url)
        .bind(sealed)
        .bind(now + Self::LONGEST_RELAY_WAIT_MS)
        .bind(was_lost)
        .execute(&self.writer)
        .await?;
        Ok(())
    }
}
