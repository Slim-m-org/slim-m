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
    use std::future::Future;
    use std::task::Poll;

    use super::*;
    use crate::config::Config;

    const NORMAL: i64 = 1;

    async fn waits(writer: &mut SqliteConnection) -> i64 {
        let asked = sqlx::query_scalar("PRAGMA synchronous");
        asked.fetch_one(writer).await.unwrap()
    }

    /// A store on a database opened as the server itself opens it.
    struct Rig {
        dir: std::path::PathBuf,
        pool: sqlx::SqlitePool,
        store: Store,
    }

    impl Rig {
        async fn new() -> Self {
            let dir = std::env::temp_dir().join(format!("slimm-loose-{}", uuid::Uuid::now_v7()));
            let config = Config {
                database_path: dir.join("slimm.db").to_string_lossy().into_owned(),
                ..Config::default()
            };
            let pool = crate::db::open(&config).await.unwrap();
            let store = Store::new(pool.clone());
            Self { dir, pool, store }
        }

        /// Of whoever writes next, through the queue as every request does.
        async fn next_waits(&self) -> i64 {
            waits(&mut self.store.begin_write().await.unwrap()).await
        }
    }

    impl Drop for Rig {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.dir);
        }
    }

    #[tokio::test]
    async fn every_connection_of_the_server_waits_for_the_disk() {
        let rig = Rig::new().await;
        let pools = [
            &rig.pool,
            &rig.store.pool,
            &rig.store.writer,
            &rig.store.folder,
        ];
        for pool in pools {
            let mut held = Vec::new();
            for _ in 0..pool.options().get_max_connections() {
                let mut conn = pool.acquire().await.unwrap();
                assert_eq!(waits(&mut conn).await, FULL);
                held.push(conn);
            }
        }
        rig.store
            .writer
            .acquire()
            .await
            .unwrap()
            .close()
            .await
            .unwrap();
        assert_eq!(rig.next_waits().await, FULL, "opened again");
    }

    #[tokio::test]
    async fn only_the_loose_write_itself_does_not_wait() {
        let rig = Rig::new().await;
        for _ in 0..3 {
            assert_eq!(
                waits(&mut rig.store.loose_writer().await.unwrap()).await,
                NORMAL
            );
            assert_eq!(rig.next_waits().await, FULL);
        }
        let user = crate::ids::UserId::generate();
        rig.store.stamp_last_online(user, 1).await.unwrap();
        assert_eq!(rig.next_waits().await, FULL);
    }

    #[tokio::test]
    async fn one_given_up_halfway_leaves_nothing_loose() {
        let rig = Rig::new().await;
        let ids = [crate::ids::MessageId::generate()];
        let mut was_cut_off = 0;
        // On a busy machine a write needs few polls, but no first poll ever finishes one.
        for polls in (0..20).chain(0..20).chain(0..20) {
            let mut write = Box::pin(rig.store.forget_pushes(&ids));
            let mut left = polls;
            let given_up = std::future::poll_fn(|cx| {
                if write.as_mut().poll(cx).is_ready() {
                    return Poll::Ready(false);
                }
                if left == 0 {
                    return Poll::Ready(true);
                }
                left -= 1;
                Poll::Pending
            });
            was_cut_off += u32::from(given_up.await);
            drop(write);
            assert_eq!(rig.next_waits().await, FULL, "after {polls} polls");
        }
        assert!(was_cut_off >= 3, "{was_cut_off}");

        let store = rig.store.clone();
        let panics = tokio::spawn(async move {
            let _loose = store.loose_writer().await.unwrap();
            panic!("on purpose");
        });
        assert!(panics.await.is_err());
        assert_eq!(rig.next_waits().await, FULL, "after a panic");
    }
}
