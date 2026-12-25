// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Copies the database file and its write-ahead log as they lie on the disk.
//!
//! The caller holds SQLite's write lock meanwhile, so nothing is added to the log and it does not
//! begin anew. Another process may still move pages from the log into the database file: the log
//! is copied after it and holds every such page, so SQLite puts a page read half moved right.
//! On a file system that can (btrfs, XFS) the copy shares the blocks and takes no time.

use std::fs::File;
use std::io;
use std::mem::ManuallyDrop;
use std::path::Path;
use std::time::{Duration, Instant};

use anyhow::{Context, bail};

use super::{folder, size_of, with_suffix};

const MIB: u64 = 1024 * 1024;
/// Written to the disk one by one, so the pace is the disk's and not that of the memory before it.
const PART: u64 = 128 * MIB;
const TELL_EVERY: Duration = Duration::from_secs(10);
/// How long the pace is watched before it is trusted to say when the copy would be done.
const TRUST_PACE_AFTER: Duration = Duration::from_secs(20);

/// How far the copy is, and when it is given up.
pub(super) struct Progress {
    total: u64,
    done: u64,
    began: Instant,
    told: Instant,
    limit: Option<Duration>,
}

impl Progress {
    pub fn new(total: u64, limit: Option<Duration>) -> Self {
        let now = Instant::now();
        Self {
            total,
            done: 0,
            began: now,
            told: now,
            limit,
        }
    }

    fn add(&mut self, bytes: u64) -> anyhow::Result<()> {
        self.done += bytes;
        if let Some(limit) = self.limit
            && too_slow(self.began.elapsed(), self.done, self.total, limit)
        {
            bail!(
                "the disk is too slow: {} of {} MiB were copied in {} seconds, and the server \
                 may not be away for more than {} minutes for a copy",
                self.done / MIB,
                self.total / MIB,
                self.began.elapsed().as_secs(),
                limit.as_secs() / 60
            );
        }
        if self.told.elapsed() >= TELL_EVERY {
            self.told = Instant::now();
            tracing::info!(
                "copying the database before the update: {} of {} MiB",
                self.done / MIB,
                self.total / MIB
            );
        }
        Ok(())
    }
}

fn too_slow(elapsed: Duration, done: u64, total: u64, limit: Duration) -> bool {
    if elapsed >= limit {
        return true;
    }
    let whole = elapsed.as_secs_f64() * total as f64 / done.max(1) as f64;
    elapsed >= TRUST_PACE_AFTER && whole > limit.as_secs_f64()
}

/// Copies `database` to `to`, and its log to where SQLite looks for the log of `to`.
pub(super) fn copy(database: &Path, to: &Path, mut progress: Progress) -> anyhow::Result<()> {
    // Never closed: closing any handle on this file drops the locks SQLite holds on it for this process.
    let from = ManuallyDrop::new(File::open(database).context("opening the database file")?);
    copy_file(&from, to, &mut progress)?;
    let log = with_suffix(database, "-wal");
    if size_of(&log) > 0 {
        let from = File::open(&log).context("opening the write-ahead log")?;
        copy_file(&from, &with_suffix(to, "-wal"), &mut progress)?;
    }
    Ok(())
}

fn copy_file(from: &File, to: &Path, progress: &mut Progress) -> anyhow::Result<()> {
    use io::Read;

    let mut file =
        folder::create_private(to).with_context(|| format!("creating {}", to.display()))?;
    loop {
        let bytes = io::copy(&mut from.take(PART), &mut file).context("copying the database")?;
        if bytes == 0 {
            break;
        }
        file.sync_data().context("writing the copy to the disk")?;
        progress.add(bytes)?;
    }
    file.sync_all().context("writing the copy to the disk")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_copy_is_given_up_when_its_pace_would_take_it_past_the_limit() {
        let limit = Duration::from_secs(300);
        let slow = |seconds, done| too_slow(Duration::from_secs(seconds), done, 1000, limit);
        assert!(!slow(19, 1), "too early to tell");
        assert!(slow(20, 60));
        assert!(!slow(20, 70));
        assert!(!slow(299, 999));
        assert!(slow(300, 999));
    }
}
