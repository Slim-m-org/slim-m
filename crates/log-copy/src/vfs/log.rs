// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What is known of one log, and how a commit in it gets to the second place.

use std::io;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::Instant;

use libsqlite3_sys::sqlite3_file;
use log_core::{DbFile, SpaceEvent};

use super::files::{self, read};
use super::{Kept, LAYER, held};
use crate::notes::Follows;
use crate::space::Space;
use crate::trace;
use crate::wal::{self, FRAME_HEAD, HEADER, Header, Place};

/// What all connections of one database have in common.
pub struct Shared {
    pub file: DbFile,
    pub path: PathBuf,
    pub known: Mutex<Known>,
}

#[derive(Default)]
pub struct Known {
    /// The last commit that is safe; missing for a file of which the second place has nothing yet.
    pub place: Option<Place>,
    /// The log that the note beside the file names.
    pub noted: Option<[u32; 2]>,
}

impl Shared {
    pub fn known(&self) -> MutexGuard<'_, Known> {
        self.known.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Before the log `salt` begins, or the log is emptied: what lies in the database file now.
    pub fn note(&self, space: &Space, salt: Option<[u32; 2]>) -> io::Result<()> {
        let mut known = self.known();
        if salt.is_some() && known.noted == salt {
            return Ok(());
        }
        let mark = known.place.map(|place| place.mark());
        // An emptied log leaves nothing to tell from, so that note is waited for.
        let save = match salt {
            Some(_) => Follows::save_beside,
            None => Follows::save,
        };
        save(&self.path, mark, space.last_made(), salt.map(wal::hex))?;
        known.noted = salt;
        Ok(())
    }
}

pub struct Log {
    /// What the second place has belongs to the log, not to one connection.
    pub shared: Arc<Shared>,
    /// The database file of the same connection.
    pub of: *mut Kept,
    /// The second place has a commit of this connection, until the write lock is given back.
    pub handed_over: bool,
    /// Where a commit ends that this connection has written and not yet synced.
    pub commit: Option<u64>,
    /// The head of a commit was written since the last sync, whether or not `commit` still knows where it ends.
    pub unsynced: bool,
    pub page: u64,
    /// Only the header was written, into an empty file. The sync of the first commit covers it, and
    /// there are no older frames that could count without it.
    pub is_only_header: bool,
}

impl Log {
    pub fn note(&self, salt: Option<[u32; 2]>) -> io::Result<()> {
        let layer = LAYER.get().ok_or(io::ErrorKind::NotFound)?;
        self.shared.note(&layer.space, salt)
    }

    /// Hands over everything from the last commit to `end` and returns when it is safe here and there.
    pub fn settle(&mut self, real: *mut sqlite3_file, end: u64) -> io::Result<()> {
        let layer = LAYER.get().ok_or(io::ErrorKind::NotFound)?;
        // SQLite's write lock keeps other writers out. Ours must stay free, or nobody could open the file meanwhile.
        let known = self.shared.known().place;
        let header = Header::read(&read(real, 0, HEADER)?)
            .ok_or_else(|| io::Error::other("the log has no header"))?;
        let from = known.filter(|place| place.salt == header.salt);
        let start = from.map_or(0, |place| place.end);
        let mut bytes = read(real, start, end)?;
        let commits = match from {
            Some(place) => header.commits(place, &bytes),
            None => header.commits(header.start(), &bytes[HEADER as usize..]),
        };
        let last = commits.last().map(|commit| commit.place);
        let last = last
            .filter(|last| last.end == end)
            .ok_or_else(|| io::Error::other("the log does not follow from the last commit"))?;
        let (file, after) = (self.shared.file.clone(), last.mark());
        let change = if let Some(before) = known {
            let before = before.mark();
            SpaceEvent::Commit {
                file,
                before,
                after,
            }
        } else {
            // The log was read first: pages a checkpoint moves meanwhile are in it as well.
            let mut all = files::whole(&self.shared.path)?;
            let file_len = all.len() as u64;
            all.append(&mut bytes);
            bytes = all;
            SpaceEvent::Base {
                file,
                file_len,
                after,
            }
        };
        // Here first: a disk that keeps its word is then never behind the second place.
        let (began, len) = (Instant::now(), bytes.len());
        files::sync(real).inspect_err(|_| layer.space.sync_failed())?;
        trace::took(began, || format!("the sync of a commit, {len} bytes"));
        let began = Instant::now();
        let at = layer.space.hand_over(change, bytes);
        let waits = held::Waits::new(at, began);
        layer.space.wait_for_commit(at);
        drop(waits);
        trace::took(began, || format!("the second place of {at}"));
        if known.is_none() {
            layer.space.note_new(&self.shared.file)?;
        }
        self.shared.known().place = Some(last);
        self.handed_over = true;
        Ok(())
    }

    /// The frame whose head this is, if it ends a commit.
    pub fn ends_commit(&mut self, bytes: &[u8], at: u64, real: *mut sqlite3_file) -> Option<u64> {
        if at == 0 || bytes.len() as u64 != FRAME_HEAD || bytes[4..8] == [0; 4] {
            return None;
        }
        if self.page == 0 {
            self.page = Header::read(&read(real, 0, HEADER).ok()?)?.page;
        }
        Some((at - HEADER) / (FRAME_HEAD + self.page) + 1)
    }

    /// Which commit is complete after this write: the head of its last frame names the database's size, and only its page may follow.
    pub fn commit_after(
        &mut self,
        commit: Option<u64>,
        bytes: &[u8],
        at: u64,
        real: *mut sqlite3_file,
    ) -> Option<u64> {
        let head = at != 0 && bytes.len() as u64 == FRAME_HEAD;
        if head && bytes[4..8] != [0; 4] {
            self.unsynced = true;
            if self.page == 0 {
                self.page = Header::read(&read(real, 0, HEADER).ok()?)?.page;
            }
            return Some(at + FRAME_HEAD + self.page);
        }
        let its_page = !head && commit == Some(at + bytes.len() as u64);
        commit.filter(|_| its_page)
    }
}
