// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Writes that a power cut may take back: how far somebody read, when they were last here.
//!
//! Every other commit is on the disk before it returns. These come often and matter little, so they
//! only go into the log file and reach the disk with the next commit that waits for it. Nobody in
//! line has to wait for them.

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use sqlx::pool::PoolConnection;
use sqlx::{Executor, Sqlite, SqliteConnection};

use super::Store;

/// What `PRAGMA synchronous` answers where a commit waits for the disk.
const FULL: i64 = 2;

/// Whether the connection that writes was told not to wait for the disk.
#[derive(Clone, Default)]
pub(super) struct Loosened(Arc<AtomicBool>);

impl Loosened {
    /// Has the next commit wait again. Runs whenever the connection comes back, also from a request
    /// that was given up halfway.
    pub(super) async fn tighten(&self, writer: &mut SqliteConnection) -> sqlx::Result<()> {
        if self.0.swap(false, Ordering::AcqRel) {
            writer.execute("PRAGMA synchronous = FULL").await?;
        }
        Ok(())
    }
}

impl Store {
    /// The turn to write something whose loss in a power cut harms nobody. Never for what a person
    /// was told is saved.
    pub(super) async fn loose_writer(&self) -> sqlx::Result<PoolConnection<Sqlite>> {
        let mut writer = self.writer.acquire().await?;
        let waits: i64 = sqlx::query_scalar("PRAGMA synchronous")
            .fetch_one(&mut *writer)
            .await?;
        if waits == FULL {
            self.loosened.0.store(true, Ordering::Release);
            writer.execute("PRAGMA synchronous = NORMAL").await?;
        }
        Ok(writer)
    }
}

#[cfg(test)]
mod tests {
    use sqlx::sqlite::SqliteSynchronous;

    use super::*;
    use crate::config::Config;

    const NORMAL: i64 = 1;

    async fn waits(writer: &mut SqliteConnection) -> i64 {
        let asked = sqlx::query_scalar("PRAGMA synchronous");
        asked.fetch_one(writer).await.unwrap()
    }

    #[tokio::test]
    async fn every_commit_waits_for_the_disk_but_a_loose_one() {
        let dir = std::env::temp_dir().join(format!("slimm-loose-{}", uuid::Uuid::now_v7()));
        let config = Config {
            database_path: dir.join("slimm.db").to_string_lossy().into_owned(),
            ..Config::default()
        };
        let pool = crate::db::connect_with(&config, SqliteSynchronous::Full)
            .await
            .unwrap();
        for _ in 0..pool.size() {
            assert_eq!(waits(&mut pool.acquire().await.unwrap()).await, FULL);
        }
        let store = Store::new(pool);
        assert_eq!(waits(&mut store.begin_write().await.unwrap()).await, FULL);

        let mut loose = store.loose_writer().await.unwrap();
        assert_eq!(waits(&mut loose).await, NORMAL);
        drop(loose);
        assert_eq!(waits(&mut store.begin_write().await.unwrap()).await, FULL);

        store
            .stamp_last_online(crate::ids::UserId::generate(), 1)
            .await
            .unwrap();
        assert_eq!(waits(&mut store.begin_write().await.unwrap()).await, FULL);
        store.close().await;
        let _ = std::fs::remove_dir_all(&dir);
    }
}
