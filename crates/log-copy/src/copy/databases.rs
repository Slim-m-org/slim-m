// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The databases of a copy: every page of what is settled, no logs.

use std::collections::{BTreeMap, BTreeSet};
use std::fs::{self, File, OpenOptions};
use std::io;
use std::os::unix::fs::FileExt;
use std::path::{Path, PathBuf};

use log_core::{
    Chain, CopyDisk, DbFile, Entry, Epoch, Heap, Mark, Note, Position, Record, ServerVersion,
    SpaceId, Standing,
};
use serde::{Deserialize, Serialize};

use super::journal::Lies;
use crate::notes::{self, Follows, Level, Runs};
use crate::wal::{Commit, HEADER, Header, Place};

/// `Standing` as it lies on the disk.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct State {
    at: Position,
    files: BTreeMap<DbFile, Mark>,
    version: Option<ServerVersion>,
    notes: BTreeMap<Note, Position>,
    #[serde(default)]
    gone: BTreeMap<DbFile, Position>,
    before_trial: Option<Box<State>>,
}

impl From<Standing> for State {
    fn from(it: Standing) -> Self {
        Self {
            at: it.at,
            files: it.files,
            version: it.version,
            notes: it.notes,
            gone: it.gone,
            before_trial: it.before_trial.map(|before| Box::new((*before).into())),
        }
    }
}

impl From<State> for Standing {
    fn from(it: State) -> Self {
        Self {
            at: it.at,
            files: it.files,
            version: it.version,
            notes: it.notes,
            gone: it.gone,
            before_trial: it.before_trial.map(|before| Box::new((*before).into())),
        }
    }
}

/// Which epoch has its home, from which record it goes on, and what it noted about who has everything.
#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
pub struct Lease {
    pub epoch: Epoch,
    pub taken: Option<Position>,
    pub store_has_all: bool,
}

impl Default for Lease {
    fn default() -> Self {
        Self {
            epoch: Epoch(0),
            taken: None,
            store_has_all: true,
        }
    }
}

/// Noted before the first page is written: a crash leaves the databases further on than their state says.
#[derive(Debug, Serialize, Deserialize)]
struct Doing {
    to: Position,
}

const STATE: &str = "state.json";
const DOING: &str = "doing.json";
const LEASE: &str = "lease.json";
const LOCK: &str = "lock";

/// The folder of one Space.
pub struct Databases {
    folder: PathBuf,
}

impl Databases {
    pub fn of(root: &Path, space: &SpaceId) -> io::Result<Self> {
        let folder = root.join(space.as_str());
        fs::create_dir_all(&folder)?;
        File::open(root)?.sync_all()?;
        Ok(Self { folder })
    }

    pub fn lease(&self) -> io::Result<Lease> {
        Ok(notes::read(&self.folder.join(LEASE))?.unwrap_or_default())
    }

    pub fn save_lease(&self, lease: Lease) -> io::Result<()> {
        notes::save(&self.folder.join(LEASE), &lease)
    }

    fn applied(&self) -> io::Result<Option<Standing>> {
        let state: Option<State> = notes::read(&self.folder.join(STATE))?;
        Ok(state.map(Standing::from))
    }

    /// Held while the databases change or are read. The end of a process gives it back.
    fn lock(&self) -> io::Result<File> {
        let mut options = OpenOptions::new();
        let options = options.write(true).create(true).truncate(false);
        let lock = options.open(self.folder.join(LOCK))?;
        lock.lock()?;
        Ok(lock)
    }

    /// Finishes what a crash cut off, then says what is here.
    pub fn recover(&self, records: &[Lies]) -> io::Result<CopyDisk> {
        let _lock = self.lock()?;
        self.finish(records)
    }

    fn finish(&self, records: &[Lies]) -> io::Result<CopyDisk> {
        let mut disk = CopyDisk {
            applied: self.applied()?,
            journal: records.iter().map(|lies| lies.entry.clone()).collect(),
            closed: Epoch(self.lease()?.epoch.0.saturating_sub(1)),
        };
        if let Some(Doing { to }) = notes::read(&self.folder.join(DOING))? {
            if let Some((entries, state)) = disk.unfinished(to) {
                let find = |entry: &Entry| {
                    let found = records.iter().rfind(|lies| lies.entry.at == entry.at);
                    found.cloned().ok_or(io::ErrorKind::NotFound)
                };
                let entries: Vec<_> = entries.iter().map(find).collect::<Result<_, _>>()?;
                self.do_apply(&entries, *state)?;
                disk.applied = self.applied()?;
            } else if disk.applied.as_ref().is_none_or(|it| it.at < to) {
                let why = format!("records on the way to {to} are missing");
                return Err(io::Error::other(why));
            }
        }
        Ok(disk)
    }

    pub fn apply(&self, entries: &[Lies], state: Standing) -> io::Result<()> {
        let _lock = self.lock()?;
        self.do_apply(entries, state)
    }

    fn do_apply(&self, entries: &[Lies], state: Standing) -> io::Result<()> {
        let state = State::from(state);
        let doing = Doing { to: state.at };
        notes::save(&self.folder.join(DOING), &doing)?;
        write_all(&self.folder, entries, None)?;
        notes::save(&self.folder.join(STATE), &state)?;
        fs::remove_file(self.folder.join(DOING))
    }

    /// Makes `state`, whose files lie in `from`, the one that lies here. Nothing was here before.
    pub fn begin_with(&self, state: Option<&Standing>, from: &Path) -> io::Result<()> {
        let Some(state) = state else {
            return Ok(());
        };
        let databases = state.files.keys().map(DbFile::as_str);
        for name in databases.chain(state.notes.keys().map(|note| note.name())) {
            let path = self.folder.join(name);
            make_room_for(&path)?;
            fs::copy(from.join(name), &path)?;
            File::open(&path)?.sync_all()?;
        }
        notes::save(&self.folder.join(STATE), &State::from(state.clone()))
    }

    /// The bytes of one database with its log folded in, exactly as of `mark`.
    pub fn exactly(
        &self,
        records: impl FnOnce() -> io::Result<Vec<Lies>>,
        file: &DbFile,
        mark: &Mark,
    ) -> io::Result<Option<Vec<u8>>> {
        let to = self.folder.join("given");
        let there = self.export(records, Some(file), &to)?;
        let fits = there.is_some_and(|it| it.files.get(file) == Some(mark));
        let bytes = fits.then(|| fs::read(to.join(file.as_str())));
        fs::remove_dir_all(to)?;
        bytes.transpose()
    }

    /// Everything that lies here as a home would take it over, settled or not, or `only` one file.
    pub fn export(
        &self,
        records: impl FnOnce() -> io::Result<Vec<Lies>>,
        only: Option<&DbFile>,
        to: &Path,
    ) -> io::Result<Option<Standing>> {
        let _lock = self.lock()?;
        // Read behind the lock, so nothing is in the databases that is not in here.
        let records = records()?;
        fs::create_dir_all(to)?;
        let mut heap = Heap::default();
        let applied = self.finish(&records)?.applied;
        applied
            .iter()
            .for_each(|state| heap.add_state(state.clone()));
        let mut lies = BTreeMap::new();
        for it in &records {
            heap.add(it.entry.clone());
            lies.insert(it.entry.at, it.clone());
        }
        if let Some(at) = heap.torn {
            return Err(io::Error::other(format!("two contents for {at}")));
        }
        let Some(chain) = heap.chain().map(Chain::counting) else {
            return Ok(None);
        };
        if let Some(at) = chain.short_of {
            return Err(io::Error::other(format!(
                "{at} was confirmed and is missing"
            )));
        }
        lay_down(&chain, &self.folder, &lies, only, to)?;
        Ok(Some(chain.standing))
    }
}

/// What a home has beside its databases once `chain` lies in `to`. `base` is the folder in which the
/// whole state lies that the chain begins with, if it begins with one.
pub fn lay_down(
    chain: &Chain,
    base: &Path,
    lies: &BTreeMap<Position, Lies>,
    only: Option<&DbFile>,
    to: &Path,
) -> io::Result<()> {
    let wanted = |file: &DbFile| only.is_none_or(|only| only == file);
    let names = chain.base.iter().flat_map(|state| {
        let files = state.files.keys().filter(|file| wanted(file));
        let notes = state.notes.keys().filter(|_| only.is_none());
        let files = files.map(DbFile::as_str);
        files.chain(notes.map(|note| note.name()))
    });
    for name in names {
        let path = to.join(name);
        make_room_for(&path)?;
        fs::copy(base.join(name), path)?;
    }
    let find = |entry: &Entry| {
        let found = lies.get(&entry.at).cloned();
        found.ok_or_else(|| io::Error::other(format!("{} is not at hand", entry.at)))
    };
    let path = chain
        .path
        .iter()
        .map(find)
        .collect::<io::Result<Vec<_>>>()?;
    write_all(to, &path, only)?;
    let standing = &chain.standing;
    for (file, mark) in standing.files.iter().filter(|(file, _)| wanted(file)) {
        let path = to.join(file.as_str());
        File::open(&path)?.sync_all()?;
        Follows::save(&path, Some(mark.clone()), Some(standing.at), None)?;
    }
    if only.is_some() {
        return Ok(());
    }
    let runs = Runs {
        last: standing.at.run,
        level: Level {
            epoch: standing.at.epoch,
            run: standing.at.run,
            version: standing.version.clone(),
        },
        files: standing.files.keys().cloned().collect(),
        gone: BTreeMap::new(),
    };
    runs.save(to)
}

fn make_room_for(path: &Path) -> io::Result<()> {
    fs::create_dir_all(path.parent().ok_or(io::ErrorKind::InvalidInput)?)
}

pub fn file_of(record: &Record) -> Option<&DbFile> {
    match record {
        Record::Commit { file, .. } | Record::Base { file, .. } | Record::Gone { file } => {
            Some(file)
        }
        _ => None,
    }
}

/// Writing a page twice does no harm, so this can always be done again. On disk when it returns.
fn write_all(folder: &Path, entries: &[Lies], only: Option<&DbFile>) -> io::Result<()> {
    let mut touched = BTreeSet::new();
    for lies in entries {
        let record = &lies.entry.record;
        let name = match record {
            Record::Note { note } => Some(note.name()),
            record => file_of(record).map(DbFile::as_str),
        };
        if only.is_some_and(|only| name.is_some_and(|name| name != only.as_str())) {
            continue;
        }
        touched.extend(name);
        write(folder, &lies.entry, || lies.bytes())
            .map_err(|err| io::Error::other(format!("{}: {err}", lies.entry.at)))?;
    }
    for name in touched {
        let path = folder.join(name);
        if path.exists() {
            File::open(&path)?.sync_all()?;
        }
        let parent = path.parent().ok_or(io::ErrorKind::InvalidInput)?;
        if parent.exists() {
            File::open(parent)?.sync_all()?;
        }
    }
    File::open(folder)?.sync_all()
}

fn write(
    folder: &Path,
    entry: &Entry,
    bytes: impl FnOnce() -> io::Result<Vec<u8>>,
) -> io::Result<()> {
    match &entry.record {
        Record::Commit {
            file,
            before,
            after,
        } => {
            let path = folder.join(file.as_str());
            let database = OpenOptions::new().read(true).write(true).open(path)?;
            let before = (before.log == after.log).then(|| Place::read(before));
            write_log(&database, before.transpose()?, after, &bytes()?)
        }
        Record::Base {
            file,
            file_len,
            after,
        } => {
            let path = folder.join(file.as_str());
            make_room_for(&path)?;
            let bytes = bytes()?;
            let split = bytes.split_at_checked(*file_len as usize);
            let (database, log) = split.ok_or(io::ErrorKind::InvalidData)?;
            fs::write(&path, database)?;
            if log.is_empty() {
                return Ok(());
            }
            let mut options = OpenOptions::new();
            write_log(
                &options.read(true).write(true).open(path)?,
                None,
                after,
                log,
            )
        }
        Record::Gone { file } => remove(&folder.join(file.as_str())),
        Record::Start { after, files, .. } => {
            for note in Note::ALL {
                remove(&folder.join(note.name()))?;
            }
            for there in notes::databases_in(folder)? {
                if after.is_none() && !files.contains_key(&there) {
                    remove(&folder.join(there.as_str()))?;
                }
            }
            Ok(())
        }
        Record::Note { note } => fs::write(folder.join(note.name()), bytes()?),
        Record::Settled => Ok(()),
    }
}

fn remove(path: &Path) -> io::Result<()> {
    match fs::remove_file(path) {
        Err(err) if err.kind() != io::ErrorKind::NotFound => Err(err),
        _ => Ok(()),
    }
}

/// Puts the pages of `log` into the database, once its checksums lead from `before` to `after`.
/// Without `before` it is a log from its beginning.
fn write_log(database: &File, before: Option<Place>, after: &Mark, log: &[u8]) -> io::Result<()> {
    let ends = |commits: &Vec<Commit>| {
        let last = commits.last().map(|commit| commit.place.mark());
        last.as_ref() == Some(after)
    };
    let (header, frames, commits) = if let Some(before) = before {
        let mut head = [0; 18];
        database.read_exact_at(&mut head, 0)?;
        let page = match u16::from_be_bytes([head[16], head[17]]) {
            1 => 65536,
            page => u64::from(page),
        };
        let mut both = [false, true].into_iter().filter_map(|big_endian| {
            let header = Header::inside(big_endian, page, before.salt)?;
            let commits = header.commits(before, log);
            ends(&commits).then_some((header, log, commits))
        });
        both.next()
    } else {
        Header::read(log).and_then(|header| {
            let frames = &log[HEADER as usize..];
            let commits = header.commits(header.start(), frames);
            ends(&commits).then_some((header, frames, commits))
        })
    }
    .ok_or_else(|| io::Error::other("the bytes do not lead to the mark that came with them"))?;
    let pages = commits.last().map_or(0, |commit| commit.pages);
    for (number, page) in header.pages(frames) {
        if number <= pages {
            database.write_all_at(page, u64::from(number - 1) * header.page)?;
        }
    }
    database.set_len(u64::from(pages) * header.page)
}
