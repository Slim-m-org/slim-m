// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Embedded SQLite access.
//!
//! Every deployment, official or self-hosted, runs one SQLite database file in
//! WAL mode inside the server process. Persistence lives behind this module so
//! a future Postgres implementation is a swap, not a rewrite.

use std::path::Path;
use std::sync::LazyLock;
use std::time::Duration;

use anyhow::Context;
use sqlx::migrate::Migrator;
use sqlx::sqlite::{SqliteConnectOptions, SqliteConnection, SqlitePoolOptions, SqliteSynchronous};
use sqlx::{AssertSqlSafe, ConnectOptions, Connection, Executor, SqlitePool};

use self::cipher::{DatabaseKey, FileState, state_of};
use crate::config::Config;

pub mod cipher;
pub(crate) mod index_file;
pub mod key_change;
pub(crate) mod leftovers;
mod migrations;
pub(crate) mod moving;
pub mod pre_update;
pub mod restored;
mod rewrite;
mod scratch;
pub mod sealing;
pub(crate) mod second_place;
pub mod snapshot;

pub use sealing::open_settled;
pub use second_place::{gone, open_for_serving};

/// How long a request waits for a free connection before it fails, rather than
/// sqlx's 30 s default holding the client for half a minute.
pub(crate) const ACQUIRE_TIMEOUT: Duration = Duration::from_secs(10);

/// SQLite's recommended cap on the rows `PRAGMA optimize` reads per index, so analysing a big table stays cheap.
pub(crate) const ANALYSIS_LIMIT: u32 = 400;

/// Cap on the write-ahead log file kept after a checkpoint, so one large transaction does not
/// leave the data volume inflated until restart.
pub(crate) const WAL_SIZE_LIMIT_BYTES: u64 = 64 * 1024 * 1024;

/// The schema this version needs.
pub(crate) static MIGRATIONS: LazyLock<Migrator> = LazyLock::new(migrations::migrator);

/// [`connect`] for a process that has this database to itself: what SQLite sorts on disk goes
/// beside it first, see [`scratch`]. Here a commit is on the disk before it returns, so a power cut
/// takes nothing that was confirmed; `store/loose_writes.rs` has the few exceptions.
pub async fn open(config: &Config) -> anyhow::Result<SqlitePool> {
    second_place::refuse_beside_a_server()?;
    let own = std::env::var_os("SQLITE_TMPDIR").filter(|dir| !dir.is_empty());
    if own.is_none() {
        scratch::use_folder_beside(Path::new(&config.database_path)).await;
    }
    let key = sealing::key_for(config)?;
    connect_with_key(config, key, SqliteSynchronous::Full).await
}

/// Opens the pool of a plain database, creating the file and its parent directory if needed, then
/// runs forward-only migrations to the current schema. No commit waits for the disk, so it is for
/// tests alone: thousands of them would only wait for each other.
pub async fn connect(config: &Config) -> anyhow::Result<SqlitePool> {
    connect_with_key(config, None, SqliteSynchronous::Normal).await
}

/// [`connect`], for a database encrypted under `key` or a new one that shall be.
pub(crate) async fn connect_with_key(
    config: &Config,
    key: Option<DatabaseKey>,
    synchronous: SqliteSynchronous,
) -> anyhow::Result<SqlitePool> {
    let path = Path::new(&config.database_path);
    if let Some(parent) = path.parent()
        && !parent.as_os_str().is_empty()
    {
        std::fs::create_dir_all(parent)
            .with_context(|| format!("creating data directory {}", parent.display()))?;
    }

    let options = SqliteConnectOptions::new()
        .filename(path)
        .create_if_missing(true)
        .busy_timeout(Duration::from_secs(5))
        .foreign_keys(true)
        .optimize_on_close(true, ANALYSIS_LIMIT);
    let opened = match key {
        Some(key) => sealed_pool(options, key, path, synchronous).await,
        None => plain_pool(options, path, synchronous).await,
    };
    let pool = opened
        .map_err(|error| scratch::told_when_full(error, &config.database_path))
        .context("opening the SQLite database")?;

    let mut first = pool.acquire().await.context("opening the database")?;
    crate::one_task::refuse_older(config, &mut first).await?;
    drop(first);
    pre_update::before_migrations(&pool, config, &MIGRATIONS).await?;
    let mut first = pool.acquire().await?;
    // Hundreds of commits on a new database, and nobody is told of one before a later commit waited.
    first.execute("PRAGMA synchronous = NORMAL").await?;
    // `run` does the same, but then no task that opens a database could move between threads.
    MIGRATIONS
        .run_direct(None, &mut *first, false)
        .await
        .map_err(|error| scratch::told_when_full(error.into(), &config.database_path))
        .context("running database migrations")?;
    if matches!(synchronous, SqliteSynchronous::Full) {
        first.execute("PRAGMA synchronous = FULL").await?;
    }
    drop(first);
    Ok(pool)
}

async fn plain_pool(
    options: SqliteConnectOptions,
    path: &Path,
    synchronous: SqliteSynchronous,
) -> anyhow::Result<SqlitePool> {
    anyhow::ensure!(
        state_of(path)? != FileState::Sealed,
        "{} is encrypted, or not a database, and was to be opened without a key",
        path.display()
    );
    let file = path.to_owned();
    let pool = pool_options().after_connect(move |conn, _| {
        let file = file.clone();
        Box::pin(async move { set_up(conn, &file, synchronous).await })
    });
    Ok(pool.connect_with(options).await?)
}

async fn sealed_pool(
    options: SqliteConnectOptions,
    key: DatabaseKey,
    path: &Path,
    synchronous: SqliteSynchronous,
) -> anyhow::Result<SqlitePool> {
    let found = state_of(path)?;
    anyhow::ensure!(
        found != FileState::Plain,
        "{} is not encrypted and was to be opened with a key",
        path.display()
    );
    // One connection first: the pool would try a wrong key again and again until its timeout.
    let mut first = options.connect().await?;
    match prepare(&mut first, &key, path, synchronous).await {
        Err(error) if is_not_a_database(&error) => {
            return Err(error).with_context(|| sealing::unreadable(path, true));
        }
        prepared => prepared?,
    }
    first.close().await?;
    // The proof, from the disk: an engine that ignored the key would have written a plain file.
    anyhow::ensure!(
        found == FileState::Sealed || state_of(path)? == FileState::Sealed,
        "{} was to be encrypted and is not",
        path.display()
    );
    let file = path.to_owned();
    let pool = pool_options()
        .after_connect(move |conn, _| {
            let (key, file) = (key.clone(), file.clone());
            Box::pin(async move { prepare(conn, &key, &file, synchronous).await })
        })
        .connect_with(options)
        .await?;
    Ok(pool)
}

fn pool_options() -> SqlitePoolOptions {
    SqlitePoolOptions::new()
        .max_connections(8)
        .acquire_timeout(ACQUIRE_TIMEOUT)
}

/// The key first: each of the settings reads the file, which without it is noise.
async fn prepare(
    conn: &mut SqliteConnection,
    key: &DatabaseKey,
    path: &Path,
    synchronous: SqliteSynchronous,
) -> Result<(), sqlx::Error> {
    cipher::unlock(conn, key).await?;
    set_up(conn, path, synchronous).await
}

async fn set_up(
    conn: &mut SqliteConnection,
    path: &Path,
    synchronous: SqliteSynchronous,
) -> Result<(), sqlx::Error> {
    index_file::keep_in_place(path);
    let synchronous = match synchronous {
        SqliteSynchronous::Normal => "NORMAL",
        _ => "FULL",
    };
    let settings = format!(
        "PRAGMA journal_mode = WAL; PRAGMA synchronous = {synchronous}; \
         PRAGMA journal_size_limit = {WAL_SIZE_LIMIT_BYTES}"
    );
    conn.execute(AssertSqlSafe(settings)).await?;
    Ok(())
}

/// `SQLITE_NOTADB`, which is also what a wrong key looks like.
fn is_not_a_database(error: &sqlx::Error) -> bool {
    let code = error
        .as_database_error()
        .and_then(sqlx::error::DatabaseError::code);
    code.is_some_and(|code| code == "26")
}
