// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Stored files in the store of the second place, for a server whose commits go to a second host.
//!
//! The sealed file is sent as it lies on the disk. A request that stored a file is answered only once
//! the store has it ([`SecondFiles::kept_since`]). A server that took over after its host was lost has
//! the database but not the files, so a file that is missing here is fetched when somebody opens it.
//! What the store has is written down in `second_files`; what must be sent, and what may go from the
//! store, follows from that table and the two of [`super::blob_ledger`], so no crash loses either.

use std::collections::BTreeMap;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use futures_util::StreamExt;
use log_copy::files::Files;
use log_core::{FileId, Stored};
use tokio::runtime::Handle;
use tokio::sync::{Notify, Semaphore};

use crate::sleep::work;
use crate::store::{SecondFile, Store};

/// Files on their way at once.
const SENDERS: usize = 4;
/// The same while a Space comes in and nobody uses it: half of what the copier takes from all Spaces.
const SENDERS_OF_ALL: usize = 8;
/// How long what the store has may stay unwritten then, so that a stop repeats little.
const NOTE_EVERY: Duration = Duration::from_secs(1);
/// How many old files one pass sends, such as those from before there was a second place.
const PASS: i64 = 200;
const EVERY: Duration = Duration::from_secs(60);
/// Later than what the visitor waits for who woke the server.
const FIRST: Duration = Duration::from_secs(2);

#[derive(Clone, Copy, PartialEq, Eq)]
enum Way {
    Sending,
    Failed,
}

#[derive(Default)]
struct Notes {
    count: u64,
    /// Files placed since the start that the store does not have yet, in the order they were placed.
    open: BTreeMap<u64, Way>,
}

struct Inner {
    files: Files,
    store: Store,
    attachments: PathBuf,
    avatars: PathBuf,
    runtime: Handle,
    turns: Semaphore,
    notes: Mutex<Notes>,
    news: Notify,
    dropping: tokio::sync::Mutex<()>,
}

#[derive(Clone)]
pub struct SecondFiles(Arc<Inner>);

impl std::fmt::Debug for SecondFiles {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("SecondFiles")
    }
}

fn stored(file: &SecondFile) -> io::Result<Stored> {
    Ok(Stored {
        file: FileId::new(file.name.clone()).map_err(io::Error::other)?,
        at: file.at,
    })
}

impl SecondFiles {
    /// `root` is the media root.
    pub fn new(files: Files, store: Store, root: &Path) -> Self {
        Self(Arc::new(Inner {
            files,
            store,
            attachments: root.join("attachments"),
            avatars: root.join("avatars"),
            runtime: Handle::current(),
            turns: Semaphore::new(SENDERS),
            notes: Mutex::default(),
            news: Notify::new(),
            dropping: tokio::sync::Mutex::default(),
        }))
    }

    fn notes(&self) -> MutexGuard<'_, Notes> {
        self.0.notes.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// The file `name` lies in its place and in the ledger.
    pub(super) fn placed(&self, name: &str) {
        let number = {
            let mut notes = self.notes();
            notes.count += 1;
            let number = notes.count;
            notes.open.insert(number, Way::Sending);
            number
        };
        let (this, name) = (self.clone(), name.to_owned());
        work::spawn("second_files", async move {
            let sent = this.send(&name).await;
            match sent {
                Ok(()) => this.notes().open.remove(&number),
                Err(err) => {
                    tracing::warn!(error = %err, file = %name, "a file is not in the second place yet");
                    this.notes().open.insert(number, Way::Failed)
                }
            };
            this.0.news.notify_waiters();
            // A picture keeps its name, so a new one is what makes the old one unneeded.
            this.tell_unneeded().await;
        });
    }

    /// For [`SecondFiles::kept_since`].
    pub fn mark(&self) -> u64 {
        self.notes().count
    }

    /// Waits for every file that was placed after `mark`; whether the store has them all.
    pub async fn kept_since(&self, mark: u64) -> bool {
        loop {
            let news = self.0.news.notified();
            {
                let notes = self.notes();
                let mut after = notes.open.range(mark + 1..).map(|(_, way)| *way);
                if after.clone().any(|way| way == Way::Failed) {
                    return false;
                }
                if after.next().is_none() {
                    return true;
                }
            }
            news.await;
        }
    }

    async fn send(&self, name: &str) -> anyhow::Result<()> {
        let inner = &self.0;
        let _turn = inner.turns.acquire().await?;
        let Some(is_picture) = inner.store.second_file_missing(name).await? else {
            return Ok(());
        };
        let path = self.folder(is_picture).join(name);
        let at = inner.store.begin_second_file(name).await?;
        let name = name.to_owned();
        let file = SecondFile { name, at };
        let (files, what) = (inner.files.clone(), stored(&file)?);
        let sum = crate::blocking::blocking(move || files.keep(what, &path)).await??;
        inner.store.end_second_file(&file, &sum).await
    }

    fn folder(&self, is_picture: bool) -> &Path {
        match is_picture {
            true => &self.0.avatars,
            false => &self.0.attachments,
        }
    }

    /// A file went, or got another content.
    pub(super) fn freed(&self) {
        let this = self.clone();
        work::spawn("second_files", async move { this.tell_unneeded().await });
    }

    async fn tell_unneeded(&self) {
        if let Err(err) = self.drop_unneeded().await {
            tracing::warn!(error = %err, "the store has not heard yet which files may go");
        }
    }

    async fn drop_unneeded(&self) -> anyhow::Result<()> {
        let _alone = self.0.dropping.lock().await;
        let gone = self.0.store.second_files_to_drop().await?;
        if gone.is_empty() {
            return Ok(());
        }
        let names: Vec<_> = gone.iter().map(stored).collect::<io::Result<_>>()?;
        let files = self.0.files.clone();
        crate::blocking::blocking(move || files.drop(&names)).await??;
        self.0.store.forget_second_files(&gone).await
    }

    /// Whether `name` is in `dir` now, because the store had it. Call it on the blocking pool.
    pub(super) fn bring(&self, dir: &Path, name: &str) -> io::Result<bool> {
        let inner = &self.0;
        if dir != inner.attachments && dir != inner.avatars {
            return Ok(false);
        }
        let newest = inner.runtime.block_on(inner.store.second_file(name));
        let Some(newest) = newest.map_err(io::Error::other)? else {
            return Ok(false);
        };
        match inner.files.fetch(stored(&newest)?, &dir.join(name)) {
            Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(false),
            done => done.map(|()| true),
        }
    }

    /// Fetches every file that is not here, as after the host was lost.
    pub(crate) async fn bring_all(&self) -> anyhow::Result<()> {
        for (name, is_picture) in self.0.store.second_files_kept().await? {
            let (this, dir) = (self.clone(), self.folder(is_picture).to_owned());
            crate::blocking::blocking(move || match dir.join(&name).exists() {
                true => Ok(true),
                false => this.bring(&dir, &name),
            })
            .await??;
        }
        Ok(())
    }

    /// Sends all that is not there yet, for a Space that just came in. Each commit waits for the other
    /// host, so many files share one. A file whose commit is missing after a stop is sent again.
    pub(crate) async fn send_all(&self) -> anyhow::Result<()> {
        let missing = self.0.store.second_files_missing(i64::MAX).await?;
        for names in missing.chunks(PASS as usize) {
            let (this, names) = (self.clone(), names.to_vec());
            let here = crate::blocking::blocking(move || this.that_are_here(names)).await?;
            let begun = self.0.store.begin_second_files(here).await?;
            self.send_together(begun).await?;
        }
        Ok(())
    }

    /// A file that was lost before the Space came must not keep the others from arriving.
    fn that_are_here(&self, mut names: Vec<String>) -> Vec<String> {
        names.retain(|name| {
            let is_here = self.path_of(name).exists();
            if !is_here {
                tracing::warn!(file = %name, "a file is recorded but was not there to send");
            }
            is_here
        });
        names
    }

    fn path_of(&self, name: &str) -> PathBuf {
        let attachment = self.0.attachments.join(name);
        match attachment.exists() {
            true => attachment,
            false => self.0.avatars.join(name),
        }
    }

    async fn send_together(&self, files: Vec<SecondFile>) -> anyhow::Result<()> {
        let sent = futures_util::stream::iter(files).map(|file| {
            let this = self.clone();
            crate::blocking::blocking(move || {
                let sum = this
                    .0
                    .files
                    .keep(stored(&file)?, &this.path_of(&file.name))?;
                io::Result::Ok((file, sum))
            })
        });
        let mut sent = sent.buffer_unordered(SENDERS_OF_ALL);
        let (mut kept, mut noted, mut failed) = (Vec::new(), Instant::now(), None);
        while let Some(done) = sent.next().await {
            match done? {
                Ok(file) => kept.push(file),
                Err(err) => failed = Some(err),
            }
            if noted.elapsed() >= NOTE_EVERY && !kept.is_empty() {
                self.0.store.end_second_files(&kept).await?;
                kept.clear();
                noted = Instant::now();
            }
        }
        self.0.store.end_second_files(&kept).await?;
        failed.map_or(Ok(()), |err| Err(err.into()))
    }

    /// Sends what is not there yet and drops what nobody needs, soon after the start and every minute.
    pub fn spawn_sweep(&self) {
        let this = self.clone();
        crate::blocking::detached(async move {
            let mut wait = FIRST;
            loop {
                tokio::time::sleep(wait).await;
                wait = EVERY;
                let _pass = work::pass().await;
                if let Err(err) = this.catch_up().await {
                    tracing::warn!(error = %err, "files wait for the second place");
                }
            }
        });
    }

    async fn catch_up(&self) -> anyhow::Result<()> {
        let is_sending = self.notes().open.values().any(|way| *way == Way::Sending);
        if !is_sending {
            // What failed is found again here, so nothing is lost by forgetting it.
            self.notes().open.clear();
            for name in self.0.store.second_files_missing(PASS).await? {
                self.send(&name).await?;
            }
        }
        self.drop_unneeded().await
    }
}

#[cfg(test)]
mod tests;
