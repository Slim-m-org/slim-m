// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Optional: every commit on a second host before anybody can read it (`crates/log-copy`).
//!
//! `SLIMM_LOG_COPY_SOCKET` names the Unix socket of the program that takes the log. Without it
//! nothing here does anything, and SQLite keeps its own file layer. With it the layer becomes the
//! process's default, so the modules' databases and whatever is opened later go through it too.

use std::path::{Path, PathBuf};
use std::sync::OnceLock;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use anyhow::{Context, bail, ensure};
use log_copy::files::Files;
use log_copy::space::Settings;
use log_core::{Epoch, ServerVersion, SpaceId};
use sqlx::sqlite::SqliteConnectOptions;
use sqlx::{Executor, SqlitePool};

use crate::config::Config;

const SOCKET: &str = "SLIMM_LOG_COPY_SOCKET";
/// Which of the databases that the second place holds is this one.
const SPACE: &str = "SLIMM_SPACE_ID";
/// Raised by whoever moves the database to another host, so that the old one can write no more.
const EPOCH: &str = "SLIMM_SPACE_EPOCH";
/// Grows with every start on whichever host; without it the starts are counted beside the database.
const RUN: &str = "SLIMM_SPACE_RUN";
/// This start only tries this version; whoever starts servers may still put the old files back.
const TRIAL: &str = "SLIMM_SPACE_TRIAL";
/// A file outside of the database's folder that says which start was level with the second place
/// last, so that an older folder somebody put back is not believed.
const NOTE: &str = "SLIMM_SPACE_NOTE";

const START_WAIT: Duration = Duration::from_secs(30);
/// Less than the time after which a supervisor ends a server that was asked to sleep.
const SLEEP_WAIT: Duration = Duration::from_secs(3);

const SQLITE_BUSY: &str = "5";

static IN_PLACE: AtomicBool = AtomicBool::new(false);
static FILES: OnceLock<Files> = OnceLock::new();

fn setting(name: &str) -> Option<String> {
    let value = std::env::var(name).ok()?;
    let value = value.trim();
    (!value.is_empty()).then(|| value.to_owned())
}

/// [`super::open`] for the server itself, with the second host if one is set.
pub async fn open_for_serving(config: &Config) -> anyhow::Result<SqlitePool> {
    if let Some(socket) = setting(SOCKET) {
        make_new(config).await.context("making a new database")?;
        put_in_place(config, &socket).with_context(|| SOCKET.to_owned())?;
        tracing::info!(%socket, "every commit waits for the second host");
    }
    let pool = super::open(config).await?;
    // A plain one that was missing here can have come back from the second place just now.
    ensure!(
        !config.database_sealing || super::cipher::is_encrypted(&pool).await?,
        "SLIMM_DATABASE_SEALING is on, but {} is not encrypted, and one with a second place is not \
         converted; turn the setting off, or encrypt the database before it gets a second place",
        config.database_path
    );
    super::restored::finish(&pool, Path::new(&config.database_path)).await?;
    Ok(pool)
}

/// The very first start brings the schema in one piece. Each migration would otherwise be sent and
/// waited for by itself, and there are hundreds of them.
async fn make_new(config: &Config) -> anyhow::Result<()> {
    let path = Path::new(&config.database_path);
    // In any later run the second place may have a database that is only missing here.
    if number(RUN)? != Some(1) || path.exists() {
        return Ok(());
    }
    let folder = folder_of(path)?;
    let new = folder.join("new.db");
    for end in ["", "-wal", "-shm"] {
        let _ = tokio::fs::remove_file(folder.join(format!("new.db{end}"))).await;
    }
    let options = SqliteConnectOptions::new()
        .filename(&new)
        .create_if_missing(true)
        .foreign_keys(true);
    let key = super::sealing::key_for(config)?;
    let sealed = key.is_some();
    let pool = super::cipher::small_pool(options, key).await?;
    // After the key. Nothing of the file counts before it has its name, so it is not synced.
    pool.execute("PRAGMA journal_mode = WAL; PRAGMA synchronous = OFF")
        .await?;
    super::MIGRATIONS.run(&pool).await?;
    sqlx::query("PRAGMA wal_checkpoint(TRUNCATE)")
        .execute(&pool)
        .await?;
    pool.close().await;
    ensure!(
        !sealed || super::cipher::state_of(&new)? == super::cipher::FileState::Sealed,
        "the new database was to be encrypted and is not"
    );
    tokio::fs::File::open(&new).await?.sync_all().await?;
    tokio::fs::rename(&new, path).await?;
    tokio::fs::File::open(&folder).await?.sync_all().await?;
    Ok(())
}

/// For a start that has one task. Whether there is a second place.
pub(crate) fn put_in_place_if_set(config: &Config) -> anyhow::Result<bool> {
    let Some(socket) = setting(SOCKET) else {
        return Ok(false);
    };
    put_in_place(config, &socket).with_context(|| SOCKET.to_owned())?;
    Ok(true)
}

/// SQLite's own file layer, with encryption and without the second place.
pub(super) const PLAIN_LAYER: &str = "multipleciphers-unix";

/// For a database at `path` that arrives and is not part of the Space yet: the layer to open it with,
/// because the one of the second place takes only the server's own.
pub(super) fn layer_beside(path: &Path) -> Option<&'static str> {
    let arrives = path.ancestors().any(|folder| folder.ends_with("moving/in"));
    (arrives && IN_PLACE.load(Ordering::Acquire)).then_some(PLAIN_LAYER)
}

/// For a database that is made anew if it is lost, and is no part of the Space.
pub(crate) fn layer_of_scratch() -> Option<&'static str> {
    IN_PLACE.load(Ordering::Acquire).then_some(PLAIN_LAYER)
}

pub(super) fn is_set() -> bool {
    setting(SOCKET).is_some()
}

/// A command-line tool would take the server's place at the second host, and the server could write no more.
pub(super) fn refuse_beside_a_server() -> anyhow::Result<()> {
    if is_set() && !IN_PLACE.load(Ordering::Acquire) {
        bail!("this command cannot open a database whose commits go to a second host ({SOCKET})");
    }
    Ok(())
}

fn put_in_place(config: &Config, socket: &str) -> anyhow::Result<()> {
    let folder = folder_of(Path::new(&config.database_path))?;
    if let Some(modules) = config.modules_dir.as_deref() {
        std::fs::create_dir_all(modules).with_context(|| format!("creating {modules}"))?;
        ensure!(
            Path::new(modules).canonicalize()? == folder.join("modules"),
            "SLIMM_MODULES_DIR has to be {}/modules, or its databases would have one copy only",
            folder.display()
        );
    }
    ensure!(
        Path::new(&config.database_path).file_name() == Some("slimm.db".as_ref()),
        "the database has to be named slimm.db to have a second place"
    );
    let settings = Settings {
        socket: socket.into(),
        space: SpaceId::new(setting(SPACE).unwrap_or_else(|| "home".into())).context(SPACE)?,
        epoch: Epoch(number(EPOCH)?.unwrap_or(1)),
        run: number(RUN)?,
        outside: setting(NOTE).map(PathBuf::from),
        trial: setting(TRIAL).is_some_and(|it| it == "1"),
        version: ServerVersion::new(env!("CARGO_PKG_VERSION"))?,
        start: START_WAIT,
    };
    let files = Files {
        socket: settings.socket.clone(),
        space: settings.space.clone(),
    };
    if let Err(err) = log_copy::vfs::register("log-copy", &folder, settings, true) {
        if log_copy::space::is_no_place(&err) {
            // Nothing is wrong here, and its exit status says so to whoever starts it again.
            log_copy::space::end_without_place(&err);
        }
        return Err(err.into());
    }
    let _ = FILES.set(files);
    IN_PLACE.store(true, Ordering::Release);
    Ok(())
}

/// The way for uploaded files, if commits go to a second host.
pub(crate) fn files() -> Option<Files> {
    FILES.get().cloned()
}

fn number(name: &'static str) -> anyhow::Result<Option<u64>> {
    setting(name).map(|it| it.parse().context(name)).transpose()
}

/// Whether nothing can be written for a while, because the second host cannot be reached.
pub(crate) fn refuses() -> bool {
    IN_PLACE.load(Ordering::Acquire) && log_copy::vfs::refuses()
}

/// Since when a commit waits for the second host, the one that does so longest.
pub(crate) fn held_up_since() -> Option<std::time::Instant> {
    log_copy::vfs::held_up_since()
}

/// Ends once [`refuses`] says so; never without a second place.
pub(crate) async fn refused() {
    if !IN_PLACE.load(Ordering::Acquire) {
        std::future::pending::<()>().await;
    }
    while !refuses() {
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
    }
}

/// Whether SQLite gave this up for that reason: nothing of it was written.
pub(crate) fn is_refusal(err: &anyhow::Error) -> bool {
    let refused = |err: &sqlx::Error| {
        if matches!(err, sqlx::Error::PoolTimedOut) {
            // It queued behind the one that waits for the second host, until its time was over.
            return refuses();
        }
        let code = err
            .as_database_error()
            .and_then(sqlx::error::DatabaseError::code);
        code.is_some_and(|code| {
            // The one before it waited for the second host for longer than SQLite waits for a turn.
            let is_behind = code == SQLITE_BUSY && IN_PLACE.load(Ordering::Acquire);
            is_behind || code == log_copy::vfs::REFUSED.to_string()
        })
    };
    err.chain()
        .filter_map(|cause| cause.downcast_ref())
        .any(refused)
}

/// Once the databases are closed and the notes of the sleep are written: whether the second place
/// has all of it. It goes on being kept there if this gives up waiting.
pub(crate) async fn fall_asleep() -> bool {
    let done = tokio::task::spawn_blocking(|| log_copy::vfs::fall_asleep(SLEEP_WAIT));
    done.await.unwrap_or(false)
}

/// Before a module's files are deleted: the second place has to forget them first.
pub async fn gone(database: PathBuf) -> std::io::Result<()> {
    let gone = tokio::task::spawn_blocking(move || log_copy::vfs::gone(&database));
    gone.await.map_err(std::io::Error::other)?
}

fn folder_of(database: &Path) -> anyhow::Result<PathBuf> {
    let parent = database.parent().filter(|p| !p.as_os_str().is_empty());
    let parent = parent.unwrap_or(Path::new("."));
    std::fs::create_dir_all(parent).with_context(|| format!("creating {}", parent.display()))?;
    Ok(parent.canonicalize()?)
}
