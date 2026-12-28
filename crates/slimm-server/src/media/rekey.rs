// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Sealing the media files again after the data key changed (`crate::blob_rekey`).
//!
//! File by file: the copy under the new key is whole and on disk before the old one goes, so
//! a kill at any moment leaves every file readable under one of the two keys, and a second pass
//! skips what the first has done. Both keys are derived here and nowhere else at once.

use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use super::blob_ledger::Placement;
use super::blob_store::{
    SEALED_SUFFIX, blocking, open_sealed_file, opens_whole, placement_at, placement_of,
};
use super::content_place::seal_from;
use super::set_aside::DAMAGED_SUFFIX;
use super::upload_session::drop_sealed_sessions;
use super::{durable, sealed_blob::BlobKeys};

/// The media folder of a stopped server, and the keys before and after.
#[derive(Clone)]
pub struct Rekey {
    root: PathBuf,
    old: BlobKeys,
    new: BlobKeys,
}

/// What became of one sealed file.
#[derive(Debug, PartialEq, Eq)]
pub enum Moved {
    /// It is under the new key, and this is where; it may have been so before.
    To(Placement),
    /// Neither key opens it whole, or it is gone. A file that is there was left alone.
    Left,
}

impl Rekey {
    pub fn new(root: impl Into<PathBuf>, old: BlobKeys, new: BlobKeys) -> Self {
        Self {
            root: root.into(),
            old,
            new,
        }
    }

    /// Seals the content blob `sha256` with `suffix` under the new key and its new name. The old
    /// file stays until [`Rekey::drop_old_content`], for the ledger row still names it.
    pub async fn content(&self, sha256: [u8; 32], suffix: String) -> io::Result<Moved> {
        let this = self.clone();
        blocking(move || {
            let dir = this.root.join("attachments");
            let named = |keys: &BlobKeys| format!("{}{suffix}", keys.stored_name(&sha256));
            let name = named(&this.new);
            let there = dir.join(&name);
            if !opens_whole(&there, &this.new, None)
                && !this.reseal(&dir.join(named(&this.old)), &there)?
            {
                return Ok(Moved::Left);
            }
            placement_of(&dir, name).map(Moved::To)
        })
        .await
    }

    /// How large the content file `stored_name` is, if it is there.
    pub fn len_of(&self, stored_name: &str) -> u64 {
        let path = self.root.join("attachments").join(stored_name);
        fs::metadata(path).map_or(0, |meta| meta.len())
    }

    /// Removes the old file of a content blob whose row names the new one.
    pub async fn drop_old_content(&self, sha256: [u8; 32], suffix: &str) -> io::Result<()> {
        let name = format!("{}{suffix}", self.old.stored_name(&sha256));
        let path = self.root.join("attachments").join(name);
        blocking(move || remove(&path)).await
    }

    /// Seals profile picture `stored_name`, which keeps its name, under the new key.
    pub async fn picture(&self, stored_name: String) -> io::Result<Moved> {
        let this = self.clone();
        blocking(move || {
            let path = this.root.join("avatars").join(&stored_name);
            if !this.in_place(&path)? {
                return Ok(Moved::Left);
            }
            placement_at(&path, stored_name).map(Moved::To)
        })
        .await
    }

    /// Everything no row names: pictures from before the ledger, export archives, and damaged files
    /// set aside. Unfinished uploads and previews under the old key go; both are made again.
    /// Answers how many files neither key opened.
    pub async fn unrecorded(&self) -> io::Result<usize> {
        let this = self.clone();
        blocking(move || {
            let mut left = 0;
            let sealed = |name: &str| name.ends_with(SEALED_SUFFIX);
            let mut found = files_under(&this.root.join("avatars"), &sealed)?;
            found.extend(files_under(&this.root.join("exports"), &sealed)?);
            let damaged = |name: &str| name.ends_with(DAMAGED_SUFFIX);
            found.extend(files_under(&this.root.join("attachments"), &damaged)?);
            for path in found {
                left += usize::from(!this.in_place(&path)?);
            }
            for path in files_under(&this.root.join("previews"), &|_| true)? {
                if opens_with(&path, &this.old)? {
                    remove(&path)?;
                }
            }
            drop_sealed_sessions(&this.root.join("uploads"))?;
            Ok(left)
        })
        .await
    }

    fn in_place(&self, path: &Path) -> io::Result<bool> {
        Ok(opens_with(path, &self.new)? || self.reseal(path, path)?)
    }

    /// Whether `to` now holds what `from` held under the old key.
    fn reseal(&self, from: &Path, to: &Path) -> io::Result<bool> {
        let dir = to.parent().unwrap_or(Path::new("."));
        let sealed = open_sealed_file(from, &self.old)
            .and_then(|mut plain| seal_from(&mut plain, dir, &self.new));
        match sealed {
            Ok((temp, _)) => durable::replace(&temp, to).inspect_err(|_| drop(remove(&temp)))?,
            Err(error) if says_unreadable(&error) => return Ok(false),
            Err(error) => return Err(error),
        }
        Ok(true)
    }
}

/// Whether the first piece of the file at `path` opens under `keys`.
fn opens_with(path: &Path, keys: &BlobKeys) -> io::Result<bool> {
    let opened = open_sealed_file(path, keys).and_then(|blob| blob.verify_start());
    match opened {
        Ok(()) => Ok(true),
        Err(error) if says_unreadable(&error) => Ok(false),
        Err(error) => Err(error),
    }
}

/// The file is gone or no key fits, as opposed to a disk that fails, where trying again helps.
fn says_unreadable(error: &io::Error) -> bool {
    matches!(
        error.kind(),
        io::ErrorKind::NotFound | io::ErrorKind::InvalidData | io::ErrorKind::UnexpectedEof
    )
}

fn files_under(dir: &Path, wanted: &dyn Fn(&str) -> bool) -> io::Result<Vec<PathBuf>> {
    let entries = match fs::read_dir(dir) {
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
        entries => entries?,
    };
    let mut found = Vec::new();
    for entry in entries {
        let entry = entry?;
        let kind = entry.file_type()?;
        if kind.is_dir() {
            found.extend(files_under(&entry.path(), wanted)?);
        } else if kind.is_file() && entry.file_name().to_str().is_some_and(wanted) {
            found.push(entry.path());
        }
    }
    Ok(found)
}

fn remove(path: &Path) -> io::Result<()> {
    super::blob_store::remove_file(path)
}
