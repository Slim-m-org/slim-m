// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Embedded SQLite access.
//!
//! Every deployment, official or self-hosted, runs one SQLite database file in
//! WAL mode inside the server process. Persistence lives behind this module so
//! a future Postgres implementation is a swap, not a rewrite.

use std::path::Path;
use std::time::Duration;

use anyhow::Context;
use sqlx::sqlite::{SqliteConnectOptions, SqliteJournalMode, SqlitePoolOptions, SqliteSynchronous};
use sqlx::{Executor, SqlitePool};

use crate::config::Config;

pub mod pre_update;
mod scratch;

/// How long a request waits for a free connection before it fails, rather than
/// sqlx's 30 s default holding the client for half a minute.
pub(crate) const ACQUIRE_TIMEOUT: Duration = Duration::from_secs(10);

/// SQLite's recommended cap on the rows `PRAGMA optimize` reads per index, so analysing a big table stays cheap.
pub(crate) const ANALYSIS_LIMIT: u32 = 400;

/// Cap on the write-ahead log file kept after a checkpoint, so one large transaction does not
/// leave the data volume inflated until restart.
pub(crate) const WAL_SIZE_LIMIT_BYTES: u64 = 64 * 1024 * 1024;

/// [`connect`] for a process that has this database to itself: what SQLite sorts on disk goes
/// beside it first, see [`scratch`]. Here a commit is on the disk before it returns, so a power cut
/// takes nothing that was confirmed; `store/loose_writes.rs` has the few exceptions.
pub async fn open(config: &Config) -> anyhow::Result<SqlitePool> {
    let own = std::env::var_os("SQLITE_TMPDIR").filter(|dir| !dir.is_empty());
    if own.is_none() {
        scratch::use_folder_beside(Path::new(&config.database_path)).await;
    }
    connect_with(config, SqliteSynchronous::Full).await
}

/// Opens the SQLite pool, creating the database and its parent directory if
/// needed, then runs forward-only migrations to the current schema. No commit waits for the disk,
/// so it is for tests alone: thousands of them would only wait for each other.
pub async fn connect(config: &Config) -> anyhow::Result<SqlitePool> {
    connect_with(config, SqliteSynchronous::Normal).await
}

pub(crate) async fn connect_with(
    config: &Config,
    synchronous: SqliteSynchronous,
) -> anyhow::Result<SqlitePool> {
    if let Some(parent) = Path::new(&config.database_path).parent()
        && !parent.as_os_str().is_empty()
    {
        std::fs::create_dir_all(parent)
            .with_context(|| format!("creating data directory {}", parent.display()))?;
    }

    let options = SqliteConnectOptions::new()
        .filename(&config.database_path)
        .create_if_missing(true)
        .journal_mode(SqliteJournalMode::Wal)
        .synchronous(synchronous)
        .busy_timeout(Duration::from_secs(5))
        .foreign_keys(true)
        .pragma("journal_size_limit", WAL_SIZE_LIMIT_BYTES.to_string())
        .optimize_on_close(true, ANALYSIS_LIMIT);

    let pool = SqlitePoolOptions::new()
        .max_connections(8)
        .acquire_timeout(ACQUIRE_TIMEOUT)
        .connect_with(options)
        .await
        .map_err(|error| scratch::told_when_full(error.into(), &config.database_path))
        .context("opening the SQLite database")?;

    let migrations = sqlx::migrate!("./migrations");
    pre_update::before_migrations(&pool, config, &migrations).await?;
    let mut first = pool.acquire().await?;
    // Hundreds of commits on a new database, and nobody is told of one before a later commit waited.
    first.execute("PRAGMA synchronous = NORMAL").await?;
    migrations
        .run(&mut *first)
        .await
        .map_err(|error| scratch::told_when_full(error.into(), &config.database_path))
        .context("running database migrations")?;
    if matches!(synchronous, SqliteSynchronous::Full) {
        first.execute("PRAGMA synchronous = FULL").await?;
    }
    drop(first);

    Ok(pool)
}
