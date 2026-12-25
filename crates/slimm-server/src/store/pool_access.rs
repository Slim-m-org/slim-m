// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Connection-level access to SQLite: the connections that only read, the one that writes, the
//! liveness ping, pool occupancy, and the two transaction openers.
//!
//! SQLite takes one writer at a time and wakes nobody when it is done: whoever finds the lock taken
//! looks again after pauses of up to 100 ms. So everything that writes shares one connection,
//! handed out in the order it was asked for, and the next in line starts when the last is through.

use std::sync::{Arc, OnceLock};
use std::time::Duration;

use sqlx::sqlite::{SqliteConnectOptions, SqlitePoolOptions};
use sqlx::{ConnectOptions, SqlitePool};

use super::{Store, log_folding, loose_writes::Loosened};
use crate::db::second_place;

/// A snapshot of [`Store::pool_stats`]: how many of the pool's connections
/// are open at all, and how many of those are currently checked out.
#[derive(Debug, Clone, Copy)]
pub struct PoolStats {
    pub max: u32,
    pub size: u32,
    pub in_use: u32,
}

/// What [`Store::new`] makes of the pool it is given. All open their connections when first used,
/// with that pool's own options and hooks.
pub(super) struct Pools {
    pub(super) readers: SqlitePool,
    pub(super) writer: SqlitePool,
    /// One connection that folds the log: see [`log_folding`].
    pub(super) folder: SqlitePool,
    pub(super) loosened: Loosened,
}

pub(super) fn split(pool: &SqlitePool) -> Pools {
    let own = || pool.options().clone().min_connections(0);
    let options = pool.connect_options().as_ref().clone();
    // A write that does not queue is refused at once, so a test finds it.
    let reading = options
        .clone()
        .pragma("query_only", "ON")
        .optimize_on_close(false, None);
    let readers = own().connect_lazy_with(reading.clone());
    // Not a request's doing, so it stays out of the log of statements.
    let folder = own()
        .max_connections(1)
        .connect_lazy_with(reading.disable_statement_logging());
    let writer = own()
        .max_connections(1)
        // Closing it analyses tables, which everybody in line would wait for.
        .idle_timeout(None)
        .max_lifetime(None);
    let loosened = Loosened::default();
    let writer = log_folding::after_each_write(writer, &folder, &loosened)
        .connect_lazy_with(options.pragma("wal_autocheckpoint", "0"));
    Pools {
        readers,
        writer,
        folder,
        loosened,
    }
}

/// A pool that hands out nothing.
fn no_connections() -> SqlitePool {
    let none = SqlitePoolOptions::new().connect_lazy_with(SqliteConnectOptions::new());
    // Closed by the call; the future only waits for connections, and there are none.
    drop(none.close());
    none
}

/// The turn to write, taken before a rule is judged and held until what it allowed is stored: see
/// [`Store::turn`].
pub struct Turn {
    pub(super) tx: sqlx::Transaction<'static, sqlx::Sqlite>,
    judge: Store,
}

impl Turn {
    /// The store to judge with, for reading only, on connections of its own: the others may all be
    /// held by requests that wait for this turn to end.
    pub fn store(&self) -> &Store {
        &self.judge
    }

    pub async fn commit(self) -> anyhow::Result<()> {
        Ok(self.tx.commit().await?)
    }
}

/// The connections kept for whoever holds the turn, opened when the first one does.
#[derive(Clone, Default)]
pub(super) struct Judging(Arc<OnceLock<SqlitePool>>);

impl Judging {
    /// More than one judge needs, for those before it may still read what they stored.
    const CONNECTIONS: u32 = 4;

    /// `pool` is the one for reading, whose options these connections share.
    fn beside(&self, pool: &SqlitePool) -> SqlitePool {
        let open = || {
            pool.options()
                .clone()
                .max_connections(Self::CONNECTIONS)
                .idle_timeout(Duration::from_secs(60))
                .connect_lazy_with(pool.connect_options().as_ref().clone())
        };
        self.0.get_or_init(open).clone()
    }
}

/// Whether this failed only for the wait: no connection came free, or another process kept the
/// lock. The statement that waited changed nothing.
pub fn is_busy(err: &anyhow::Error) -> bool {
    const SQLITE_BUSY: i32 = 5;
    let found = err.chain().find_map(|cause| cause.downcast_ref());
    match found {
        Some(sqlx::Error::PoolTimedOut) => true,
        Some(sqlx::Error::Database(error)) => {
            let code = error.code().and_then(|code| code.parse::<i32>().ok());
            // The low byte is the kind, whatever detail the rest adds.
            code.is_some_and(|code| code & 0xff == SQLITE_BUSY)
        }
        _ => false,
    }
}

impl Store {
    /// Takes the turn to write. Nobody else stores anything until it is used up or dropped, so
    /// what is read meanwhile with [`Turn::store`] is what the write will meet. Whoever holds it
    /// uses no other store until then.
    pub async fn turn(&self) -> anyhow::Result<Turn> {
        let tx = self.begin_write().await?;
        let judge = Self {
            pool: self.judging.beside(&self.pool),
            // A judge who wants to write is refused and does not queue for its own turn.
            writer: no_connections(),
            ..self.clone()
        };
        Ok(Turn { tx, judge })
    }

    /// Confirms the database answers a trivial query. Backs the liveness probe.
    pub async fn ping(&self) -> anyhow::Result<()> {
        let _: i64 = sqlx::query_scalar("SELECT 1").fetch_one(&self.pool).await?;
        Ok(())
    }

    /// Closes every connection, once it has done what it is doing. Closing the pool that
    /// [`Store::new`] was given closes none of these.
    pub async fn close(&self) {
        self.writer.close().await;
        self.folder.close().await;
        self.pool.close().await;
        if let Some(judges) = self.judging.0.get() {
            judges.close().await;
        }
    }

    /// Live occupancy of the connections that read, for `/metrics`'s pool gauges.
    /// `max` is read off the pool's own configuration rather than duplicated as
    /// a constant, so it can never drift from what `db::connect` actually set.
    pub fn pool_stats(&self) -> PoolStats {
        let size = self.pool.size();
        let idle = u32::try_from(self.pool.num_idle()).unwrap_or(size);
        PoolStats {
            max: self.pool.options().get_max_connections(),
            size,
            in_use: size.saturating_sub(idle),
        }
    }

    /// Waits for the turn to write and opens a transaction with it.
    ///
    /// The turn lasts until the transaction is committed or dropped, so whoever
    /// holds one awaits nothing that writes through `self`: that would queue
    /// behind its own turn until the wait times out.
    ///
    /// `IMMEDIATE` takes SQLite's lock at once. A plain `BEGIN` takes a read
    /// snapshot on its first statement and asks for the lock later, and if
    /// another process wrote in between, SQLite refuses it without waiting.
    pub(crate) async fn begin_write(
        &self,
    ) -> Result<sqlx::Transaction<'static, sqlx::Sqlite>, sqlx::Error> {
        // Whoever has the turn may wait for the second place, and then nobody in line gets one.
        tokio::select! {
            biased;
            turn = self.writer.begin_with("BEGIN IMMEDIATE") => turn,
            () = second_place::refused() => Err(sqlx::Error::PoolTimedOut),
        }
    }

    /// Opens a transaction that only reads, for a consistent snapshot across
    /// several statements.
    ///
    /// The deferred `BEGIN` is right here and only here: nothing in it ever
    /// asks for the write lock, and SQLite refuses a write in it.
    pub async fn begin_read(&self) -> Result<sqlx::Transaction<'_, sqlx::Sqlite>, sqlx::Error> {
        self.pool.begin().await
    }
}
