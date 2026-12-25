// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Databases that a start brings from the second place, because the ones here are older or missing or
//! cannot be trusted. Until the fetch is over, a start that finds it cut off puts everything back.

use std::collections::{BTreeMap, BTreeSet};
use std::fs::{self, File};
use std::io;
use std::path::{Path, PathBuf};

use log_core::{DbFile, Mark, Position};
use serde::{Deserialize, Serialize};

use crate::notes::{self, Follows, Runs, databases_in, with};

const NOTE: &str = "log-copy-fetching.json";
/// What the fetch that is under way took out of the way.
const ASIDE: &str = "log-copy-aside";
/// What the first fetch since the last level run replaced. For people, until the next level run.
const REPLACED: &str = "log-copy-replaced";
/// What belongs to a database. Its shared index is made anew by whoever opens it.
const PARTS: [&str; 3] = ["", "-wal", "-mark"];

#[derive(Debug, Serialize, Deserialize)]
struct Fetching {
    /// The databases that go out of the way or arrive.
    files: BTreeSet<DbFile>,
    /// All of them are aside, so whatever has one of their names here has arrived.
    aside: bool,
    /// The names and deletions that were noted before.
    names: Runs,
}

pub struct Fetch<'a> {
    pub root: &'a Path,
}

impl Fetch<'_> {
    fn read(&self) -> io::Result<Option<Fetching>> {
        notes::read(&self.root.join(NOTE))
    }

    fn save(&self, note: &Fetching) -> io::Result<()> {
        notes::save(&self.root.join(NOTE), note)
    }

    fn end(&self) -> io::Result<()> {
        fs::remove_file(self.root.join(NOTE))?;
        sync_folder(self.root)
    }

    pub fn begin(&self, names: Runs) -> io::Result<()> {
        self.save(&Fetching {
            files: BTreeSet::new(),
            aside: false,
            names,
        })
    }

    /// `all`: the folder is an older one, so nothing in it counts, whatever its name is.
    pub fn set_aside(&self, files: &BTreeMap<DbFile, Option<Mark>>, all: bool) -> io::Result<()> {
        let mut note = self.read()?.ok_or(io::ErrorKind::NotFound)?;
        note.files = files.keys().cloned().collect();
        if all {
            note.files.extend(databases_in(self.root)?);
        }
        self.save(&note)?;
        for file in &note.files {
            move_parts(self.root, &self.root.join(ASIDE), file)?;
        }
        note.aside = true;
        self.save(&note)
    }

    /// `write` fills a new file under another name and fails unless all of it came.
    pub fn receive(
        &self,
        file: &DbFile,
        write: impl FnOnce(&mut File) -> io::Result<()>,
    ) -> io::Result<()> {
        let database = self.root.join(file.as_str());
        let folder = database.parent().ok_or(io::ErrorKind::InvalidInput)?;
        fs::create_dir_all(folder)?;
        sync_folder(self.root)?;
        let new = with(&database, ".new");
        let mut to = File::create(&new)?;
        write(&mut to)?;
        to.sync_all()?;
        fs::rename(&new, &database)?;
        sync_folder(folder)
    }

    pub fn save_marks(
        &self,
        from: Position,
        files: &BTreeMap<DbFile, Option<Mark>>,
    ) -> io::Result<()> {
        for (file, mark) in files.iter().filter(|(_, mark)| mark.is_some()) {
            let database = self.root.join(file.as_str());
            Follows::save(&database, mark.clone(), Some(from), None)?;
        }
        Ok(())
    }

    /// From here on what arrived counts. A crash in here leaves only files nobody asks for.
    pub fn done(&self) -> io::Result<()> {
        let files = self.read()?.map(|note| note.files).unwrap_or_default();
        self.end()?;
        let (aside, replaced) = (self.root.join(ASIDE), self.root.join(REPLACED));
        for file in &files {
            // A later one was itself fetched, so it can be had again.
            if !PARTS.iter().any(|end| part(&replaced, file, end).exists()) {
                move_parts(&aside, &replaced, file)?;
            }
        }
        remove_folder(&aside)
    }

    /// The second place has everything that is here now.
    pub fn forget_replaced(&self) -> io::Result<()> {
        remove_folder(&self.root.join(REPLACED))
    }

    /// Puts back what a cut-off fetch took away, and says what was noted then. Can itself be cut off.
    pub fn undo(&self) -> io::Result<Option<Runs>> {
        let Some(mut note) = self.read()? else {
            remove_folder(&self.root.join(ASIDE))?;
            return Ok(None);
        };
        if note.aside {
            for file in &note.files {
                let database = self.root.join(file.as_str());
                notes::delete(&database)?;
                let _ = fs::remove_file(with(&database, ".new"));
            }
            note.aside = false;
            self.save(&note)?;
        }
        for file in &note.files {
            move_parts(&self.root.join(ASIDE), self.root, file)?;
        }
        Ok(Some(note.names))
    }

    /// Leaves no fetch cut off here, and says what is noted now.
    pub fn put_back(&self) -> io::Result<Runs> {
        let mut runs = Runs::read(self.root)?;
        if let Some(before) = self.undo()? {
            // The number of the last start stays, or one would be given out twice.
            runs = Runs {
                last: runs.last,
                ..before
            };
            runs.save(self.root)?;
            self.undone()?;
        }
        Ok(runs)
    }

    /// Once the names from [`Fetch::undo`] are saved.
    pub fn undone(&self) -> io::Result<()> {
        self.end()
    }
}

fn part(folder: &Path, file: &DbFile, end: &str) -> PathBuf {
    with(&folder.join(file.as_str()), end)
}

fn move_parts(from: &Path, to: &Path, file: &DbFile) -> io::Result<()> {
    let _ = fs::remove_file(part(from, file, "-shm"));
    for end in PARTS {
        let (old, new) = (part(from, file, end), part(to, file, end));
        // Also a link that leads nowhere has to go.
        if let Err(err) = fs::symlink_metadata(&old) {
            match err.kind() {
                io::ErrorKind::NotFound => continue,
                _ => return Err(err),
            }
        }
        let folders = old.parent().zip(new.parent());
        let (old_folder, new_folder) = folders.ok_or(io::ErrorKind::InvalidInput)?;
        fs::create_dir_all(new_folder)?;
        fs::rename(&old, &new)?;
        for folder in [new_folder, to, old_folder] {
            sync_folder(folder)?;
        }
    }
    Ok(())
}

fn sync_folder(folder: &Path) -> io::Result<()> {
    File::open(folder)?.sync_all()
}

fn remove_folder(folder: &Path) -> io::Result<()> {
    match fs::remove_dir_all(folder) {
        Err(err) if err.kind() != io::ErrorKind::NotFound => Err(err),
        _ => Ok(()),
    }
}
