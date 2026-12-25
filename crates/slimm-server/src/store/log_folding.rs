// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Folds the write-ahead log into the database beside the connection that writes.
//!
//! SQLite does this by itself every thousand pages, on the connection that wrote the last of them,
//! and waits for the disk. With one such connection everybody in line would wait along.

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use sqlx::SqlitePool;
use sqlx::sqlite::SqlitePoolOptions;

/// SQLite's own measure for when folding is worth it.
const WORTH_IT_PAGES: i64 = 1_000;

/// The log starts over only when it is folded to its end, which never happens beside somebody who
/// goes on writing. From this length the writing connection folds what little is left.
const TOO_LONG_PAGES: i64 = (crate::db::WAL_SIZE_LIMIT_BYTES / 4_096).cast_signed();

const PAUSE: Duration = Duration::from_millis(50);

struct Folding {
    folder: SqlitePool,
    is_running: AtomicBool,
    is_too_long: AtomicBool,
}

/// Has every write that ends look after the log, with the work done on `folder`.
pub(super) fn after_each_write(
    writer: SqlitePoolOptions,
    folder: &SqlitePool,
) -> SqlitePoolOptions {
    Arc::new(Folding::on(folder)).after_each_write(writer)
}

impl Folding {
    fn on(folder: &SqlitePool) -> Self {
        Self {
            folder: folder.clone(),
            is_running: AtomicBool::new(false),
            is_too_long: AtomicBool::new(false),
        }
    }

    fn after_each_write(self: Arc<Self>, writer: SqlitePoolOptions) -> SqlitePoolOptions {
        writer.after_release(move |conn, _| {
            let folding = self.clone();
            Box::pin(async move {
                if folding.is_too_long.swap(false, Ordering::Relaxed) {
                    fold(&mut *conn).await?;
                }
                if !folding.is_running.swap(true, Ordering::AcqRel) {
                    tokio::spawn(async move { folding.run().await });
                }
                Ok(true)
            })
        })
    }

    async fn run(&self) {
        // Cleared before the look at the log, so a write that ends after it starts the next run.
        loop {
            tokio::time::sleep(PAUSE).await;
            self.is_running.store(false, Ordering::Release);
            match self.fold_if_worth_it().await {
                Ok(true) if !self.is_running.swap(true, Ordering::AcqRel) => {}
                Ok(_) => return,
                Err(error) => {
                    // The next write tries again.
                    tracing::debug!(%error, "the write-ahead log was not folded");
                    return;
                }
            }
        }
    }

    async fn fold_if_worth_it(&self) -> sqlx::Result<bool> {
        let (_, pages, folded): (i64, i64, i64) = sqlx::query_as("PRAGMA wal_checkpoint(NOOP)")
            .fetch_one(&self.folder)
            .await?;
        if pages > TOO_LONG_PAGES {
            self.is_too_long.store(true, Ordering::Relaxed);
        }
        if pages - folded < WORTH_IT_PAGES {
            return Ok(false);
        }
        fold(&self.folder).await?;
        Ok(true)
    }
}

/// `PASSIVE` waits for nobody and keeps nobody waiting for the lock.
async fn fold<'c>(on: impl sqlx::SqliteExecutor<'c>) -> sqlx::Result<()> {
    let _: i64 = sqlx::query_scalar("PRAGMA wal_checkpoint(PASSIVE)")
        .fetch_one(on)
        .await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use sqlx::sqlite::{SqliteConnectOptions, SqliteJournalMode};

    use super::*;

    struct Rig {
        dir: std::path::PathBuf,
        folding: Arc<Folding>,
        writer: SqlitePool,
    }

    impl Drop for Rig {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.dir);
        }
    }

    impl Rig {
        async fn new() -> Self {
            let dir = std::env::temp_dir().join(format!("slimm-folding-{}", uuid::Uuid::now_v7()));
            std::fs::create_dir_all(&dir).unwrap();
            let options = SqliteConnectOptions::new()
                .filename(dir.join("slimm.db"))
                .create_if_missing(true)
                .journal_mode(SqliteJournalMode::Wal);
            let folder = SqlitePool::connect_with(options.clone()).await.unwrap();
            let folding = Arc::new(Folding::on(&folder));
            let writer = SqlitePoolOptions::new().max_connections(1);
            let writer = folding.clone().after_each_write(writer);
            let writer = writer.connect_lazy_with(options.pragma("wal_autocheckpoint", "0"));
            let rig = Self {
                dir,
                folding,
                writer,
            };
            rig.write("CREATE TABLE lab (body BLOB)").await;
            rig
        }

        async fn write(&self, sql: &'static str) {
            sqlx::query(sql).execute(&self.writer).await.unwrap();
        }

        /// How long the log is, and how much of it is folded.
        async fn log(&self) -> (i64, i64) {
            let (_, pages, folded): (i64, i64, i64) = sqlx::query_as("PRAGMA wal_checkpoint(NOOP)")
                .fetch_one(&self.folding.folder)
                .await
                .unwrap();
            (pages, folded)
        }
    }

    const MANY_PAGES: &str = "INSERT INTO lab VALUES (zeroblob(6000000))";

    #[tokio::test]
    async fn a_long_log_is_folded_while_somebody_else_has_the_turn() {
        let rig = Rig::new().await;
        rig.write(MANY_PAGES).await;
        let _turn = rig.writer.begin_with("BEGIN IMMEDIATE").await.unwrap();
        let (pages, folded) = rig.log().await;
        assert!(pages > WORTH_IT_PAGES && folded < pages, "{folded}/{pages}");
        let folded = async {
            while rig.log().await != (pages, pages) {
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        };
        tokio::time::timeout(Duration::from_secs(20), folded)
            .await
            .expect("the log is not folded");
    }

    #[tokio::test]
    async fn a_log_that_grew_too_long_starts_over() {
        let rig = Rig::new().await;
        // Nothing folds beside the writer, as if it could never keep up.
        rig.folding.is_running.store(true, Ordering::Release);
        rig.write(MANY_PAGES).await;
        rig.folding.is_too_long.store(true, Ordering::Relaxed);
        rig.write("DELETE FROM lab WHERE body IS NULL").await;
        rig.write("INSERT INTO lab VALUES (1)").await;
        let (pages, _) = rig.log().await;
        assert!(pages < WORTH_IT_PAGES, "{pages}");
    }
}
