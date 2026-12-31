// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Folds the write-ahead log into the database beside the connection that writes.
//!
//! SQLite does this by itself every thousand pages, on the connection that wrote the last of them,
//! and waits for the disk. With one such connection everybody in line would wait along.

use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Weak};
use std::time::Duration;

use sqlx::SqlitePool;
use sqlx::sqlite::SqlitePoolOptions;

use super::loose_writes::Loosened;

/// SQLite's own measure for when folding is worth it.
const WORTH_IT_PAGES: i64 = 1_000;

/// The log starts over only when it is folded to its end, which never happens beside somebody who
/// goes on writing. From this length the writing connection folds what little is left. Every commit
/// waits for the log to be on the disk, and that takes three times as long while the file grows.
const TOO_LONG_PAGES: i64 = 2 * WORTH_IT_PAGES;

const PAUSE: Duration = Duration::from_millis(50);

/// The connection that folds holds a copy of the schema, so it goes when nothing was written for
/// this long. Opening it again takes a few milliseconds, which nobody waits for.
const REST_AFTER: Duration = Duration::from_secs(20);

struct Folding {
    folder: SqlitePool,
    loosened: Loosened,
    is_running: AtomicBool,
    is_too_long: AtomicBool,
    is_resting: AtomicBool,
    looks: AtomicU64,
    rest_after: Duration,
}

/// Has every write that ends look after the log, with the work done on `folder`, and the next one
/// wait for the disk again.
pub(super) fn after_each_write(
    writer: SqlitePoolOptions,
    folder: &SqlitePool,
    loosened: &Loosened,
) -> SqlitePoolOptions {
    let folding = Folding {
        loosened: loosened.clone(),
        ..Folding::on(folder)
    };
    Arc::new(folding).after_each_write(writer)
}

impl Folding {
    fn on(folder: &SqlitePool) -> Self {
        Self {
            folder: folder.clone(),
            loosened: Loosened::default(),
            is_running: AtomicBool::new(false),
            is_too_long: AtomicBool::new(false),
            is_resting: AtomicBool::new(false),
            looks: AtomicU64::new(0),
            rest_after: REST_AFTER,
        }
    }

    fn after_each_write(self: Arc<Self>, writer: SqlitePoolOptions) -> SqlitePoolOptions {
        writer.after_release(move |conn, _| {
            let folding = self.clone();
            Box::pin(async move {
                folding.loosened.tighten(&mut *conn).await?;
                if folding.is_too_long.swap(false, Ordering::Relaxed) {
                    fold(&mut *conn).await?;
                }
                if !folding.is_running.swap(true, Ordering::AcqRel) {
                    crate::blocking::detached(Self::look_after(Arc::downgrade(&folding)));
                }
                Ok(true)
            })
        })
    }

    /// Between two looks it holds nothing, so a store that is gone opens the database no more and
    /// whoever needs the file alone gets it.
    async fn look_after(folding: Weak<Self>) {
        Self::run(&folding).await;
        let is_first = |it: Arc<Self>| !it.is_resting.swap(true, Ordering::AcqRel);
        if folding.upgrade().is_some_and(is_first) {
            Self::rest(&folding).await;
        }
    }

    async fn run(folding: &Weak<Self>) {
        // Cleared before the look at the log, so a write that ends after it starts the next run.
        loop {
            tokio::time::sleep(PAUSE).await;
            let Some(folding) = folding.upgrade() else {
                return;
            };
            folding.is_running.store(false, Ordering::Release);
            folding.looks.fetch_add(1, Ordering::AcqRel);
            match folding.fold_if_worth_it().await {
                Ok(true) if !folding.is_running.swap(true, Ordering::AcqRel) => {}
                Ok(_) => return,
                Err(error) => {
                    // The next write tries again.
                    tracing::debug!(%error, "the write-ahead log was not folded");
                    return;
                }
            }
        }
    }

    /// Closes the connection once no write has asked for a look for a while. Nothing is timed after
    /// that until the next one.
    async fn rest(folding: &Weak<Self>) {
        let mut seen = None;
        loop {
            let Some(folding_now) = folding.upgrade() else {
                return;
            };
            let looks = folding_now.looks.load(Ordering::Acquire);
            if seen == Some(looks) {
                folding_now.close_idle().await;
                return;
            }
            seen = Some(looks);
            let rest_after = folding_now.rest_after;
            drop(folding_now);
            tokio::time::sleep(rest_after).await;
        }
    }

    async fn close_idle(&self) {
        self.is_resting.store(false, Ordering::Release);
        if let Some(idle) = self.folder.try_acquire()
            && let Err(error) = idle.close().await
        {
            tracing::debug!(%error, "the connection that folds did not close cleanly");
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
    use sqlx::ConnectOptions;
    use sqlx::sqlite::{SqliteConnectOptions, SqliteJournalMode};

    use super::*;

    struct Folder(std::path::PathBuf);

    impl Drop for Folder {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    struct Rig {
        dir: Folder,
        folding: Arc<Folding>,
        writer: SqlitePool,
    }

    impl Rig {
        async fn new() -> Self {
            Self::resting_after(REST_AFTER).await
        }

        async fn resting_after(rest_after: Duration) -> Self {
            let dir = std::env::temp_dir().join(format!("slimm-folding-{}", uuid::Uuid::now_v7()));
            std::fs::create_dir_all(&dir).unwrap();
            let options = SqliteConnectOptions::new()
                .filename(dir.join("slimm.db"))
                .create_if_missing(true)
                .journal_mode(SqliteJournalMode::Wal);
            let folder = SqlitePoolOptions::new().max_connections(1);
            let folder = folder.connect_with(options.clone()).await.unwrap();
            let folding = Arc::new(Folding {
                rest_after,
                ..Folding::on(&folder)
            });
            let writer = SqlitePoolOptions::new().max_connections(1);
            let writer = folding.clone().after_each_write(writer);
            let writer = writer.connect_lazy_with(options.pragma("wal_autocheckpoint", "0"));
            let rig = Self {
                dir: Folder(dir),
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
        // Nobody looks after the log until it was seen that there is something to fold.
        while rig.folding.is_running.swap(true, Ordering::AcqRel) {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        rig.log().await;
        rig.write(MANY_PAGES).await;
        let _turn = rig.writer.begin_with("BEGIN IMMEDIATE").await.unwrap();
        let (pages, folded) = rig.log().await;
        assert!(pages > WORTH_IT_PAGES && folded < pages, "{folded}/{pages}");
        tokio::spawn(Folding::look_after(Arc::downgrade(&rig.folding)));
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
    async fn a_store_that_is_gone_leaves_the_database_to_others() {
        let rig = Rig::new().await;
        // Longer than a look waits, and far shorter than the rest that follows it.
        tokio::time::sleep(PAUSE * 4).await;
        rig.write(MANY_PAGES).await;
        let Rig {
            dir,
            folding,
            writer,
        } = rig;
        let looks_after = Arc::downgrade(&folding);
        drop((writer, folding));
        let options = SqliteConnectOptions::new().filename(dir.0.join("slimm.db"));
        let mut other = options.connect().await.unwrap();
        // Refused for as long as anybody else has the file open.
        let gone = async {
            while sqlx::query_scalar::<_, String>("PRAGMA journal_mode = DELETE")
                .fetch_one(&mut other)
                .await
                .is_err()
            {
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        };
        let in_time = tokio::time::timeout(REST_AFTER / 2, gone).await;
        in_time.expect("something still has the database open");
        assert_eq!(looks_after.strong_count(), 0);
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

    #[tokio::test]
    async fn a_log_of_some_megabytes_is_too_long_already() {
        let rig = Rig::new().await;
        rig.folding.is_running.store(true, Ordering::Release);
        for _ in 0..2 {
            rig.write(MANY_PAGES).await;
        }
        // A connection on its way back to the pool takes the mark off again.
        let _held = rig.writer.acquire().await.unwrap();
        rig.folding.fold_if_worth_it().await.unwrap();
        assert!(rig.folding.is_too_long.load(Ordering::Relaxed));
    }

    #[tokio::test]
    async fn the_connection_that_folds_is_closed_after_a_quiet_time_and_opened_again() {
        let rig = Rig::resting_after(Duration::from_millis(300)).await;
        let folder = &rig.folding.folder;
        let until_closed = async || {
            let closed = async {
                while folder.size() != 0 {
                    tokio::time::sleep(Duration::from_millis(10)).await;
                }
            };
            let in_time = tokio::time::timeout(Duration::from_secs(20), closed).await;
            in_time.expect("it stays open");
        };
        until_closed().await;
        assert!(!rig.folding.is_resting.load(Ordering::Acquire));

        rig.write(MANY_PAGES).await;
        let opened = async {
            while folder.size() == 0 {
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        };
        let in_time = tokio::time::timeout(Duration::from_secs(20), opened).await;
        in_time.expect("nobody looks after the log");
        until_closed().await;
        let (pages, folded) = rig.log().await;
        assert!(
            pages > WORTH_IT_PAGES && folded == pages,
            "{folded}/{pages}"
        );
    }
}
