// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The folder of copies: their names, how many stay, and when they go.
//!
//! A copy is named `slimm-step<from>-for<steps>-<UTC time>.db`, which `scripts/lib` reads too.
//! Only a finished copy has that shape; an unfinished one ends in [`UNFINISHED`].

use std::fs::{File, TryLockError};
use std::io;
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::time::Duration;

use anyhow::Context;
use jiff::civil::DateTime;
use jiff::tz::TimeZone;
use jiff::{Timestamp, ToSpan};

use crate::arrange::Arrange as _;
use crate::config::Config;
use crate::db::leftovers::is_readable;
use crate::sleep::work;

pub const FOLDER: &str = "pre-update";
pub(super) const UNFINISHED: &str = ".partial";
const PREFIX: &str = "slimm-step";
const KEPT: usize = 2;
const TIME: &str = "%Y%m%dT%H%M%SZ";
const LOOK_EVERY: Duration = Duration::from_secs(60 * 60);

pub(super) struct Copy {
    pub path: PathBuf,
    pub from: i64,
    pub steps: usize,
    pub taken: Timestamp,
}

pub(super) fn beside(database: &Path) -> PathBuf {
    let folder = database.parent().filter(|dir| !dir.as_os_str().is_empty());
    folder.unwrap_or(Path::new(".")).join(FOLDER)
}

/// Only the server's user may look inside.
pub(super) fn create(folder: &Path) -> io::Result<()> {
    std::fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(folder)
}

pub(super) fn create_private(file: &Path) -> io::Result<File> {
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create_new(true).mode(0o600).open(file)
}

/// Held while a copy is made, so another process neither removes it half made nor makes a second.
/// Some mounted folders have no such locks, and there it goes on without.
pub(super) async fn take_turn(folder: &Path) -> anyhow::Result<Option<File>> {
    let file = tokio::fs::File::open(folder)
        .await
        .with_context(|| format!("opening {}", folder.display()))?
        .into_std()
        .await;
    let locked = crate::blocking::blocking(move || file.lock().map(|()| file)).await?;
    Ok(locked
        .inspect_err(|error| tracing::debug!(%error, "the folder of copies cannot be locked"))
        .ok())
}

/// Puts the names in the folder on the disk, where the file system knows how to.
pub(super) fn sync(folder: &Path) {
    if let Err(error) = File::open(folder).and_then(|folder| folder.sync_all()) {
        tracing::debug!(%error, "the folder of copies cannot be synced");
    }
}

pub(super) fn name(from: i64, steps: usize) -> String {
    let now = Timestamp::now().to_zoned(TimeZone::UTC);
    format!("{PREFIX}{from:04}-for{steps}-{}.db", now.strftime(TIME))
}

fn parse(path: PathBuf) -> Option<Copy> {
    let name = path.file_name()?.to_str()?;
    let rest = name.strip_prefix(PREFIX)?.strip_suffix(".db")?;
    let (from, rest) = rest.split_once("-for")?;
    let (steps, taken) = rest.split_once('-')?;
    let taken = DateTime::strptime(TIME, taken).ok()?;
    let taken = taken.to_zoned(TimeZone::UTC).ok()?.timestamp();
    Some(Copy {
        from: from.parse().ok()?,
        steps: steps.parse().ok()?,
        taken,
        path,
    })
}

fn files(folder: &Path) -> Vec<PathBuf> {
    let Ok(entries) = std::fs::read_dir(folder) else {
        return Vec::new();
    };
    entries.flatten().map(|entry| entry.path()).collect()
}

/// The finished copies, newest first.
pub(super) fn copies(folder: &Path) -> Vec<Copy> {
    let mut found: Vec<Copy> = files(folder).into_iter().filter_map(parse).collect();
    found.arrange_by_key(|copy| std::cmp::Reverse((copy.taken, copy.from)));
    found
}

pub(super) fn remove(path: &Path) {
    if let Err(error) = std::fs::remove_file(path)
        && error.kind() != io::ErrorKind::NotFound
    {
        tracing::warn!(%error, path = %path.display(), "could not delete a copy of the database");
    }
}

/// What a killed or failed copy left, with the journal SQLite may have put beside it.
pub(super) fn remove_unfinished(folder: &Path) {
    for path in files(folder) {
        let name = path.file_name().and_then(std::ffi::OsStr::to_str);
        if name.is_some_and(|name| name.contains(UNFINISHED)) {
            remove(&path);
        }
    }
}

/// Every file of a copy, finished or not, with the log or journal beside it.
pub(super) fn of_copies(folder: &Path) -> Vec<PathBuf> {
    let mut found = files(folder);
    found.retain(|path| {
        let name = path.file_name().and_then(std::ffi::OsStr::to_str);
        name.is_some_and(|name| name.starts_with(PREFIX))
    });
    found
}

/// Those of [`of_copies`] that anybody with the disk can read.
pub(super) fn readable(folder: &Path) -> Vec<PathBuf> {
    let mut found = of_copies(folder);
    found.retain(|path| is_readable(path));
    found
}

pub(super) fn keep_newest(folder: &Path) {
    for old in copies(folder).into_iter().skip(KEPT) {
        remove(&old.path);
    }
}

/// Deletes copies older than `keep_days`, and unfinished ones nobody is writing.
pub fn expire(folder: &Path, keep_days: u32) {
    let Ok(turn) = File::open(folder) else {
        return;
    };
    if matches!(turn.try_lock(), Err(TryLockError::WouldBlock)) {
        return;
    }
    remove_unfinished(folder);
    let kept_for = (i64::from(keep_days) * 24).hours();
    let Ok(oldest) = Timestamp::now().checked_sub(kept_for) else {
        return;
    };
    for copy in copies(folder) {
        if copy.taken < oldest {
            tracing::info!(path = %copy.path.display(), keep_days, "deleting an old copy of the database");
            remove(&copy.path);
        }
    }
}

/// [`expire`] for as long as the server runs, a read-only one too. Called once the database is
/// open, when the only copy of this start is made: without a folder by then there is nothing to do.
pub fn spawn_expiry(config: &Config) {
    let folder = beside(Path::new(&config.database_path));
    if !folder.is_dir() {
        return;
    }
    let keep_days = config.pre_update_keep_days.get();
    crate::blocking::detached(async move {
        let mut look = tokio::time::interval(LOOK_EVERY);
        loop {
            look.tick().await;
            let _pass = work::pass().await;
            expire(&folder, keep_days);
        }
    });
}
