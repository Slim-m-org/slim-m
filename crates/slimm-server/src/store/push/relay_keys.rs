// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The keys this server got for itself from push relays, and when it may ask for the next one.
//!
//! A row that the data key does not open counts as no key: the server simply asks for a new one,
//! so these rows are not among those that keep a server from starting on the wrong data key.

use crate::store::Store;

/// Where this server stands with one relay. Not `Debug`, so the key cannot reach a log.
#[derive(Default)]
pub(crate) struct RelayKeyRow {
    pub(crate) key: Option<String>,
    pub(crate) tries: u32,
    next_try_at: i64,
}

impl RelayKeyRow {
    /// How long until the relay may be asked for a key again.
    pub(crate) fn wait_ms(&self, now: i64) -> i64 {
        match self.next_try_at - now {
            wait if wait > Store::LONGEST_RELAY_WAIT_MS => 0,
            wait => wait.max(0),
        }
    }
}

fn context(relay_url: &str) -> String {
    format!("push relay key {relay_url}")
}

impl Store {
    /// The longest a next try is ever planned ahead. One that is further away was written under a
    /// wrong clock.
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
        let key = sealed.and_then(|sealed| {
            let opened = self.data_key.open(&context(relay_url), &sealed);
            opened
                .inspect_err(|_| tracing::warn!("push: the data key does not open the relay key"))
                .ok()
        });
        Ok(RelayKeyRow {
            key,
            tries: u32::try_from(tries).unwrap_or(u32::MAX),
            next_try_at,
        })
    }

    /// Takes the try that is due and plans the one after it, before the relay is asked: a server
    /// that dies while asking still keeps to the pauses. False when no try is due.
    pub(crate) async fn begin_relay_try(
        &self,
        relay_url: &str,
        now: i64,
        next_try_at: i64,
    ) -> anyhow::Result<bool> {
        let taken = sqlx::query(
            "INSERT INTO push_relay_keys (relay_url, tries, next_try_at) VALUES (?1, 1, ?3)
             ON CONFLICT (relay_url) DO UPDATE SET tries = tries + 1, next_try_at = excluded.next_try_at
             WHERE next_try_at <= ?2 OR next_try_at > ?2 + ?4",
        )
        .bind(relay_url)
        .bind(now)
        .bind(next_try_at)
        .bind(Self::LONGEST_RELAY_WAIT_MS)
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

    /// Keeps `key`, and lets a day pass before the relay is asked for another one.
    pub(crate) async fn keep_relay_key(
        &self,
        relay_url: &str,
        key: &str,
        now: i64,
    ) -> anyhow::Result<()> {
        let sealed = self.data_key.seal(&context(relay_url), key)?;
        sqlx::query(
            "INSERT INTO push_relay_keys (relay_url, sealed_key, next_try_at) VALUES (?1, ?2, ?3)
             ON CONFLICT (relay_url) DO UPDATE
             SET sealed_key = excluded.sealed_key, tries = 0, next_try_at = excluded.next_try_at",
        )
        .bind(relay_url)
        .bind(sealed)
        .bind(now + Self::LONGEST_RELAY_WAIT_MS)
        .execute(&self.writer)
        .await?;
        Ok(())
    }
}
