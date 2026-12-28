// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The copy of the database made before an update runs new database steps (decision 0158), so that
//! there is a way back to the version before.
//!
//! It lies in `pre-update/` beside the database, holds everything the database held, and is
//! deleted after [`Config::pre_update_keep_days`]. It has the database's own pages ([`pages`]), so the
//! copy of an encrypted database is encrypted under the same key. It is attached to a connection of
//! the caller's pool, which gives it that key.

mod folder;
mod key;
mod pages;

use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use anyhow::{Context, ensure};
use sqlx::migrate::Migrator;
use sqlx::pool::PoolConnection;
use sqlx::{Connection, Sqlite, SqlitePool};

use super::cipher::{self, FileState};
use super::second_place;
use crate::config::{Config, PreUpdateCopy};

pub use folder::{FOLDER, expire, spawn_expiry};
pub(super) use key::{remove_all, remove_readable};

/// Left free beside the copy and the update itself.
const SPARE_BYTES: u64 = 256 * 1024 * 1024;

/// The longest a copy may keep the server away, unless the copy is required.
const LONGEST: Duration = Duration::from_secs(5 * 60);

/// Holds why the last update ran without a copy, for the admin alert.
const SKIPPED: &str = "skipped";

/// How long the alert about an update without a copy stays open.
const SKIPPED_FOR: Duration = Duration::from_secs(3 * 24 * 60 * 60);

/// The database steps that are about to run on a database that has some already.
struct Update {
    /// The newest step the database has.
    from: i64,
    /// How many steps this version has, which tells its update from any other.
    steps: usize,
}

/// Copies the database when `migrations` has steps for it and it is not new.
pub async fn before_migrations(
    pool: &SqlitePool,
    config: &Config,
    migrations: &Migrator,
) -> anyhow::Result<()> {
    let free = |path: &Path| crate::capacity::host::disk_bytes(path).map(|(free, _)| free);
    run(pool, config, migrations, free).await
}

async fn run(
    pool: &SqlitePool,
    config: &Config,
    migrations: &Migrator,
    free: impl Fn(&Path) -> Option<u64>,
) -> anyhow::Result<()> {
    let database = Path::new(&config.database_path);
    let folder = folder::beside(database);
    folder::expire(&folder, config.pre_update_keep_days.get());
    let Some(update) = pending(pool, migrations).await? else {
        return Ok(());
    };
    if config.pre_update_copy == PreUpdateCopy::Off {
        tracing::info!("no copy of the database before this update: SLIMM_PRE_UPDATE_COPY is off");
        return Ok(());
    }
    if second_place::is_set() {
        return without_one_beside_a_second_place(config.pre_update_copy);
    }
    let limit = (config.pre_update_copy == PreUpdateCopy::On).then_some(LONGEST);
    let Err(error) = take(pool, database, &folder, &update, limit, free).await else {
        let _ = tokio::fs::remove_file(folder.join(SKIPPED)).await;
        return Ok(());
    };
    if config.pre_update_copy == PreUpdateCopy::Required {
        return Err(error.context(
            "no copy of the database could be made and SLIMM_PRE_UPDATE_COPY is required, so the \
             update did not run. The database is unchanged: free some space, or start the version \
             that ran before",
        ));
    }
    let reason = format!("{error:#}");
    tracing::warn!(
        error = reason,
        "UPDATING WITHOUT A COPY of the database: there is no automatic way back to the version \
         before. Take a backup by hand (docs/OPERATING.md, Updating)"
    );
    let told = format!(
        "The last update ran without a copy of the database ({reason}), so there is no automatic \
         way back to the version before. Take a backup now (docs/OPERATING.md, Updating)."
    );
    let kept = match folder::create(&folder) {
        Ok(()) => tokio::fs::write(folder.join(SKIPPED), told).await,
        Err(error) => Err(error),
    };
    if let Err(error) = kept {
        tracing::warn!(%error, "could not keep the note about the missing copy for the admins");
    }
    Ok(())
}

/// Whoever put an older copy back would get the newer state from there at the next start.
fn without_one_beside_a_second_place(asked: PreUpdateCopy) -> anyhow::Result<()> {
    ensure!(
        asked != PreUpdateCopy::Required,
        "SLIMM_PRE_UPDATE_COPY is required, but no copy is made of a database whose commits go to \
         a second place: that place would bring the newer state back over it. The update did not \
         run and the database is unchanged. Set SLIMM_PRE_UPDATE_COPY=off once you have another \
         way back"
    );
    tracing::warn!(
        "no copy of the database before this update, because its commits go to a second place, \
         which would bring the newer state back over it. The way back to the version before is \
         that place's own. SLIMM_PRE_UPDATE_COPY=off says that this is meant"
    );
    Ok(())
}

/// The finished copies of `database`, by their path from its folder.
pub fn copies_beside(database: &Path) -> Vec<String> {
    folder::copies(&folder::beside(database))
        .iter()
        .filter_map(|copy| copy.path.file_name()?.to_str())
        .map(|name| format!("{FOLDER}/{name}"))
        .collect()
}

/// The alert's sentence while a recent update had to do without a copy.
pub fn skipped_problem(database_folder: &Path) -> Option<String> {
    let note = database_folder.join(FOLDER).join(SKIPPED);
    let age = std::fs::metadata(&note).ok()?.modified().ok()?.elapsed();
    if age.is_ok_and(|age| age > SKIPPED_FOR) {
        return None;
    }
    std::fs::read_to_string(note).ok()
}

/// `None` for a new database, one that is current, and one this version will refuse to touch.
async fn pending(pool: &SqlitePool, migrations: &Migrator) -> anyhow::Result<Option<Update>> {
    let recorded: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM sqlite_schema WHERE name = '_sqlx_migrations')",
    )
    .fetch_one(pool)
    .await
    .context("looking for applied migrations")?;
    if !recorded {
        return Ok(None);
    }
    let applied: Vec<(i64, Vec<u8>)> =
        sqlx::query_as("SELECT version, checksum FROM _sqlx_migrations WHERE success")
            .fetch_all(pool)
            .await
            .context("reading which migrations are applied")?;
    let Some(from) = applied.iter().map(|(version, _)| *version).max() else {
        return Ok(None);
    };
    let known = |version: i64, checksum: &[u8]| {
        migrations
            .iter()
            .any(|step| step.version == version && *step.checksum == *checksum)
    };
    if !applied.iter().all(|(version, sum)| known(*version, sum)) {
        return Ok(None);
    }
    let done = |version: i64| applied.iter().any(|(done, _)| *done == version);
    let update = Update {
        from,
        steps: migrations.iter().count(),
    };
    Ok(migrations
        .iter()
        .any(|step| !done(step.version))
        .then_some(update))
}

async fn take(
    pool: &SqlitePool,
    database: &Path,
    folder: &Path,
    update: &Update,
    limit: Option<Duration>,
    free: impl Fn(&Path) -> Option<u64>,
) -> anyhow::Result<()> {
    folder::create(folder).with_context(|| format!("creating {}", folder.display()))?;
    let _turn = folder::take_turn(folder).await?;
    folder::remove_unfinished(folder);
    let earlier = folder::copies(folder);
    let same_update = |copy: &&folder::Copy| copy.steps == update.steps;
    // Only the newest: an older one is from before somebody went back, and misses what came since.
    if let Some(kept) = earlier
        .first()
        .filter(same_update)
        .filter(|copy| copy.from < update.from)
    {
        tracing::info!(
            path = %kept.path.display(),
            "this update was begun before; the copy from before it is kept, no second one is made"
        );
        return Ok(());
    }

    let bytes = size_of(database) + size_of(&with_suffix(database, "-wal"));
    // Once for the copy, once for what the update itself writes.
    let needed = bytes.saturating_mul(2).saturating_add(SPARE_BYTES);
    if let Some(free) = free(folder) {
        ensure!(
            free >= needed,
            "not enough room: {} MiB are free beside the database, and the copy and the update \
             need {}",
            free / (1024 * 1024),
            needed.div_ceil(1024 * 1024)
        );
    }

    let copy = folder.join(folder::name(update.from, update.steps));
    let unfinished = with_suffix(&copy, folder::UNFINISHED);
    tracing::info!(
        mib = bytes / (1024 * 1024),
        "copying the database before the update; the server answers when the copy and the update \
         are done"
    );
    let started = Instant::now();
    let progress = pages::Progress::new(bytes, limit);
    let written = match write(pool, database, &unfinished, progress, update.from).await {
        Ok(()) => tokio::fs::rename(&unfinished, &copy)
            .await
            .with_context(|| format!("naming the copy {}", copy.display())),
        Err(error) => Err(error),
    };
    if let Err(error) = written {
        folder::remove_unfinished(folder);
        return Err(error);
    }
    folder::sync(folder);
    for replaced in earlier.iter().filter(same_update) {
        if replaced.from == update.from && replaced.path != copy {
            folder::remove(&replaced.path);
        }
    }
    folder::keep_newest(folder);
    // By its path, since a restore script older than these copies takes that too.
    tracing::info!(
        elapsed_ms = started.elapsed().as_millis(),
        "copied the database before this update. To go back to the version before, stop the \
         server and run: docker compose run --rm restore --force --db-snapshot {} \
         (docs/OPERATING.md, Updating)",
        copy.display()
    );
    Ok(())
}

/// Writes the copy into `unfinished`, puts it on the disk and opens it once.
async fn write(
    pool: &SqlitePool,
    database: &Path,
    unfinished: &Path,
    progress: pages::Progress,
    from: i64,
) -> anyhow::Result<()> {
    let name = unfinished.to_str().context("its path is not UTF-8")?;
    let is_encrypted = cipher::is_encrypted(pool)
        .await
        .context("asking whether the database is encrypted")?;
    let mut conn = pool.acquire().await.context("opening the database")?;
    let mut turn = conn
        .begin_with("BEGIN IMMEDIATE")
        .await
        .context("waiting for whoever else writes to the database")?;
    let pages: i64 = sqlx::query_scalar("PRAGMA main.page_count")
        .fetch_one(&mut *turn)
        .await
        .context("reading the size of the database")?;
    let (source, copy) = (database.to_owned(), unfinished.to_owned());
    tokio::task::spawn_blocking(move || pages::copy(&source, &copy, progress)).await??;
    turn.rollback()
        .await
        .context("letting go of the database")?;
    settle(&mut conn, name, pages, from)
        .await
        .inspect_err(|_| {
            // The copy may still be attached to it.
            conn.close_on_drop();
        })?;
    ensure!(
        !is_encrypted || cipher::state_of(unfinished)? == FileState::Sealed,
        "the database is encrypted and the copy is not"
    );
    let finished = tokio::fs::File::open(unfinished).await;
    finished
        .context("opening the finished copy")?
        .sync_all()
        .await
        .context("writing the copy to the disk")
}

/// Makes the copy one file without a log, and reads which step it is at. Whether every page is
/// sound is asked when somebody goes back, since that takes minutes on a large database.
async fn settle(
    conn: &mut PoolConnection<Sqlite>,
    copy: &str,
    pages: i64,
    from: i64,
) -> anyhow::Result<()> {
    sqlx::query("ATTACH DATABASE ? AS pre_update_copy")
        .bind(copy)
        .execute(&mut **conn)
        .await
        .context("opening the copy")?;
    let mode: String = sqlx::query_scalar("PRAGMA pre_update_copy.journal_mode = DELETE")
        .fetch_one(&mut **conn)
        .await
        .context("putting the log into the copy")?;
    ensure!(mode == "delete", "the log of the copy stayed beside it");
    let copied: i64 = sqlx::query_scalar("PRAGMA pre_update_copy.page_count")
        .fetch_one(&mut **conn)
        .await
        .context("reading the size of the copy")?;
    ensure!(
        copied == pages,
        "the copy has {copied} pages and the database {pages}"
    );
    let step: Option<i64> = sqlx::query_scalar(
        "SELECT max(version) FROM pre_update_copy._sqlx_migrations WHERE success",
    )
    .fetch_one(&mut **conn)
    .await
    .context("reading the step of the copy")?;
    ensure!(
        step == Some(from),
        "the copy is at step {step:?} and the database was at {from}"
    );
    sqlx::query("DETACH DATABASE pre_update_copy")
        .execute(&mut **conn)
        .await
        .context("closing the copy")?;
    Ok(())
}

fn size_of(path: &Path) -> u64 {
    std::fs::metadata(path).map_or(0, |meta| meta.len())
}

fn with_suffix(path: &Path, suffix: &str) -> PathBuf {
    let mut name = path.as_os_str().to_owned();
    name.push(suffix);
    name.into()
}

#[cfg(test)]
mod tests;
