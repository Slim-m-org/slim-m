// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a home keeps beside its databases, so that a start can tell which state each file is in.

use std::collections::{BTreeMap, BTreeSet};
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::os::unix::fs::{FileExt, MetadataExt, fchown};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Instant;

use log_core::{DbFile, Epoch, FileAtHome, Hex16, Mark, Position, Run, ServerVersion, Trust};
use serde::{Deserialize, Serialize, de::DeserializeOwned};

use crate::trace;
use crate::wal::{self, Place};

/// Beside a database: which log follows which state, saved before a new log begins or the old one is emptied.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Follows {
    /// Everything up to here is folded into the database file. Missing: it was never in a second place.
    pub mark: Option<Mark>,
    pub at: Option<Position>,
    /// The salts of the log that begins now; missing while the log is empty.
    pub log: Option<Hex16>,
    database: Seen,
}

/// Size and time of change. Another program that folds the log changes them.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
struct Seen {
    len: u64,
    changed: i64,
}

impl Seen {
    fn of(database: &Path) -> io::Result<Self> {
        let now = fs::metadata(database)?;
        Ok(Self {
            len: now.len(),
            changed: now.mtime() * 1_000_000_000 + now.mtime_nsec(),
        })
    }
}

/// The path with `end` behind its name.
pub(crate) fn with(path: &Path, end: &str) -> PathBuf {
    let mut name = path.as_os_str().to_owned();
    name.push(end);
    name.into()
}

fn beside(database: &Path) -> PathBuf {
    with(database, "-mark")
}

pub fn log_of(database: &Path) -> PathBuf {
    with(database, "-wal")
}

impl Follows {
    pub fn save(
        database: &Path,
        mark: Option<Mark>,
        at: Option<Position>,
        log: Option<Hex16>,
    ) -> io::Result<()> {
        save(&beside(database), &Self::now(database, mark, at, log)?)
    }

    /// The same without waiting for the disk. Lost in a power cut, it leaves the one before, which
    /// does not fit the new log, and the next start fetches the database.
    pub fn save_beside(
        database: &Path,
        mark: Option<Mark>,
        at: Option<Position>,
        log: Option<Hex16>,
    ) -> io::Result<()> {
        let path = beside(database);
        put(&path, &Self::now(database, mark, at, log)?)?;
        let force = move || {
            if let Err(err) = force(&path) {
                eprintln!("log-copy: {}: {err}", path.display());
            }
        };
        let force = std::thread::Builder::new()
            .name("log-copy-mark".into())
            .spawn(force);
        force.map(drop)
    }

    fn now(
        database: &Path,
        mark: Option<Mark>,
        at: Option<Position>,
        log: Option<Hex16>,
    ) -> io::Result<Self> {
        Ok(Self {
            mark,
            at,
            log,
            database: Seen::of(database)?,
        })
    }

    pub fn remove(database: &Path) -> io::Result<()> {
        match fs::remove_file(beside(database)) {
            Err(err) if err.kind() != io::ErrorKind::NotFound => Err(err),
            _ => Ok(()),
        }
    }
}

/// The runs of this home and what the last level one left.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Runs {
    pub last: Run,
    #[serde(default)]
    pub level: Level,
    /// The databases of which something was confirmed: those of the level run and new ones since.
    #[serde(default)]
    pub files: BTreeSet<DbFile>,
    /// Each with its `gone` record, noted before that is sent. Nothing else counts as a deletion.
    #[serde(default)]
    pub gone: BTreeMap<DbFile, Position>,
}

/// The last run that was level. Kept a second time outside of the folder, so that an older folder shows.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Level {
    pub epoch: Epoch,
    pub run: Run,
    pub version: Option<ServerVersion>,
}

const RUNS: &str = "log-copy.json";

impl Runs {
    pub fn read(root: &Path) -> io::Result<Self> {
        Ok(read(&root.join(RUNS))?.unwrap_or_default())
    }

    pub fn save(&self, root: &Path) -> io::Result<()> {
        save(&root.join(RUNS), self)
    }
}

/// These databases are those of a version that is only tried. Saved before its first run writes, and
/// gone with the first level run after it or with the files when the ones from before are put back.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Tried {
    pub version: ServerVersion,
    /// The state that counts until this version is found good.
    pub before: BTreeMap<DbFile, Mark>,
}

const TRIED: &str = "log-copy-trial.json";

impl Tried {
    /// For a run of `version`: what it tries, and whether the files here may be believed.
    pub(crate) fn begin(
        root: &Path,
        version: &ServerVersion,
        is_trial: bool,
        look: &Look,
    ) -> io::Result<(Option<Self>, bool)> {
        let path = root.join(TRIED);
        let known = read::<Self>(&path)?;
        let is_own = known.as_ref().is_none_or(|it| it.version == *version);
        if !is_trial || !is_own {
            return Ok((None, is_own));
        }
        let mark = |(file, it): (&DbFile, &Found)| (file.clone(), it.home.mark.clone());
        let tried = known.unwrap_or_else(|| Self {
            version: version.clone(),
            before: look.found.iter().map(mark).collect(),
        });
        save(&path, &tried)?;
        Ok((Some(tried), true))
    }

    pub(crate) fn is_over(root: &Path) -> io::Result<()> {
        match fs::remove_file(root.join(TRIED)) {
            Ok(()) => File::open(root)?.sync_all(),
            Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(()),
            Err(err) => Err(err),
        }
    }
}

/// Whether a sync failed here. The next one may report a success although the disk has nothing of it,
/// and reading shows what is only in memory. The file is there before it is needed: a full or
/// failing disk may not take a new one, and a note that itself is only in memory lasts as long as the lie.
pub struct DiskNote {
    file: File,
    /// The file says so already, and no sync failed since. A start then has one sync less to wait for.
    says_well: AtomicBool,
}

const DISK: &str = "log-copy-disk";

impl DiskNote {
    pub fn open(root: &Path) -> io::Result<(Self, bool)> {
        let mut options = OpenOptions::new();
        let options = options.read(true).write(true).create(true).truncate(false);
        let file = options.open(root.join(DISK))?;
        // Whoever looks first may be another user than the one who writes here later.
        let (its, folder) = (file.metadata()?, fs::metadata(root)?);
        if (its.uid(), its.gid()) != (folder.uid(), folder.gid()) {
            fchown(&file, Some(folder.uid()), Some(folder.gid()))?;
        }
        let mut said = *b"0";
        if file.read_at(&mut said, 0)? == 0 {
            let note = Self {
                file,
                says_well: AtomicBool::new(false),
            };
            note.is_well()?;
            File::open(root)?.sync_all()?;
            return Ok((note, false));
        }
        let says_well = said == *b"0";
        let note = Self {
            file,
            says_well: AtomicBool::new(says_well),
        };
        Ok((note, !says_well))
    }

    /// The files here were found or brought to be what the second place has.
    pub fn is_well(&self) -> io::Result<()> {
        if self.says_well.load(Ordering::Acquire) {
            return Ok(());
        }
        self.file.write_all_at(b"0", 0)?;
        self.file.sync_all()?;
        self.says_well.store(true, Ordering::Release);
        Ok(())
    }

    pub fn has_failed(&self) {
        self.says_well.store(false, Ordering::Release);
        let noted = self
            .file
            .write_all_at(b"1", 0)
            .and_then(|()| self.file.sync_all());
        if let Err(err) = noted {
            eprintln!("log-copy: the note of a failed sync: {err}");
        }
    }
}

/// Whole or not at all while the system runs.
fn put(path: &Path, what: &impl Serialize) -> io::Result<()> {
    let new = with(path, ".new");
    fs::write(&new, serde_json::to_vec(what)?)?;
    fs::rename(&new, path)
}

fn force(path: &Path) -> io::Result<()> {
    File::open(path)?.sync_all()?;
    let folder = path.parent().ok_or(io::ErrorKind::InvalidInput)?;
    File::open(folder)?.sync_all()
}

pub fn read<T: DeserializeOwned>(path: &Path) -> io::Result<Option<T>> {
    match fs::read(path) {
        Ok(text) => Ok(Some(serde_json::from_slice(&text)?)),
        Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(err) => Err(err),
    }
}

/// Whole or not at all, also after a power cut.
pub fn save(path: &Path, what: &impl Serialize) -> io::Result<()> {
    let began = Instant::now();
    let new = with(path, ".new");
    let mut file = File::create(&new)?;
    file.write_all(&serde_json::to_vec(what)?)?;
    file.sync_all()?;
    fs::rename(&new, path)?;
    let folder = path.parent().ok_or(io::ErrorKind::InvalidInput)?;
    File::open(folder)?.sync_all()?;
    trace::took(began, || format!("two syncs for {}", path.display()));
    Ok(())
}

/// A database as a start finds it, before SQLite opens it.
pub struct Found {
    pub place: Place,
    pub home: FileAtHome,
}

/// The databases in a folder, by the names they may have. A note without its database counts too.
pub(crate) fn databases_in(root: &Path) -> io::Result<BTreeSet<DbFile>> {
    let mut names = vec!["slimm.db".to_owned()];
    match fs::read_dir(root.join("modules")) {
        Ok(entries) => {
            for entry in entries {
                let name = entry?.file_name().to_string_lossy().into_owned();
                names.push(format!("modules/{name}"));
            }
        }
        Err(err) if err.kind() == io::ErrorKind::NotFound => {}
        Err(err) => return Err(err),
    }
    let named = names
        .iter()
        .map(|name| name.strip_suffix("-mark").unwrap_or(name));
    Ok(named.filter_map(|name| DbFile::new(name).ok()).collect())
}

/// What a start finds before SQLite opens anything.
#[derive(Default)]
pub struct Look {
    pub found: BTreeMap<DbFile, Found>,
    /// Something of them was confirmed, and the file, its log or its note is not there or cannot be read.
    pub missing: BTreeSet<DbFile>,
}

/// Only before SQLite has any of these files open: closing one here would drop the locks of this process.
/// Finishes the deletions that were noted and cut off.
pub fn look(root: &Path, runs: &Runs, disk: &DiskNote) -> io::Result<Look> {
    let mut look = Look::default();
    let mut files = databases_in(root)?;
    files.extend(runs.files.iter().cloned());
    for file in files {
        let database = root.join(file.as_str());
        let known = runs.files.contains(&file);
        let note = read::<Follows>(&beside(&database));
        if let Some(gone) = runs.gone.get(&file) {
            let since = note.as_ref().ok().and_then(Option::as_ref);
            // A later one was made again since.
            if since.and_then(|note| note.at) < Some(*gone) {
                delete(&database)?;
                continue;
            }
        }
        let known =
            known || note.is_err() || matches!(&note, Ok(Some(note)) if note.mark.is_some());
        let it = note.and_then(|note| look_at(&database, note.as_ref(), known, runs, disk));
        match it {
            Ok(Some(it)) => drop(look.found.insert(file, it)),
            Ok(None) if known => drop(look.missing.insert(file)),
            Ok(None) => {}
            Err(err) if known => {
                eprintln!("log-copy: {}: {err}", database.display());
                look.missing.insert(file);
            }
            Err(err) => return Err(err),
        }
    }
    Ok(look)
}

pub(crate) fn delete(database: &Path) -> io::Result<()> {
    for end in ["", "-wal", "-shm", "-mark"] {
        match fs::remove_file(with(database, end)) {
            Err(err) if err.kind() != io::ErrorKind::NotFound => return Err(err),
            _ => {}
        }
    }
    match File::open(database.parent().ok_or(io::ErrorKind::InvalidInput)?) {
        Ok(folder) => folder.sync_all(),
        Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(err) => Err(err),
    }
}

/// `None`: there is no commit here that anybody could know of.
fn look_at(
    database: &Path,
    note: Option<&Follows>,
    known: bool,
    runs: &Runs,
    disk: &DiskNote,
) -> io::Result<Option<Found>> {
    let now = match Seen::of(database) {
        Err(err) if err.kind() == io::ErrorKind::NotFound => return Ok(None),
        now => now?,
    };
    let log = log_of(database);
    let noted_log = note.is_some_and(|note| note.log.is_some());
    if known && (note.is_none() || (noted_log && !log.try_exists()?)) {
        return Ok(None);
    }
    let (salt, last) = last_commit(&log, disk)?;
    let trusted = |note: &Follows| match (&note.log, salt) {
        (Some(noted), Some(salt)) if *noted == wal::hex(salt) => {
            last.is_some() || note.database == now
        }
        // The new header never reached the disk.
        (_, None) => note.database == now,
        (_, Some(_)) => last.is_some_and(|last| Some(last.mark()) == note.mark),
    };
    let (place, whole) = match (last, note) {
        (Some(place), Some(note)) => (place, trusted(note)),
        (Some(place), None) => (place, true),
        (None, Some(note)) => match &note.mark {
            Some(mark) => (Place::read(mark)?, trusted(note)),
            None => return Ok(None),
        },
        (None, None) if runs.level.run == 0 && now.len > 0 => {
            if !in_wal_mode(database)? {
                let why = format!("{} is not in WAL mode", database.display());
                return Err(io::Error::other(why));
            }
            (Place::EMPTY, true)
        }
        (None, None) => return Ok(None),
    };
    let home = FileAtHome {
        mark: place.mark(),
        log_follows: note.and_then(|note| note.mark.clone()),
        follows_at: note.and_then(|note| note.at),
        trust: if whole { Trust::Whole } else { Trust::Touched },
    };
    Ok(Some(Found { place, home }))
}

/// What reading shows may only be in memory: written anew it is on the disk, or this fails.
pub fn write_anew(database: &Path) -> io::Result<()> {
    let note: Option<Follows> = read(&beside(database))?;
    for path in [log_of(database), database.to_owned()] {
        if !path.try_exists()? {
            continue;
        }
        let new = with(&path, ".new");
        fs::copy(&path, &new)?;
        File::open(&new)?.sync_all()?;
        fs::rename(&new, &path)?;
    }
    let folder = database.parent().ok_or(io::ErrorKind::InvalidInput)?;
    File::open(folder)?.sync_all()?;
    // The new file has another time of change.
    note.map_or(Ok(()), |note| {
        Follows::save(database, note.mark, note.at, note.log)
    })
}

/// The database file says so itself (sqlite.org/fileformat2.html, section 1.3.3).
fn in_wal_mode(database: &Path) -> io::Result<bool> {
    let mut head = [0; 20];
    File::open(database)?.read_exact(&mut head)?;
    Ok(head[18..] == [2, 2])
}

/// The salts of the log and its last whole commit. What is found is forced to disk, as nobody knows whether it was.
fn last_commit(log: &Path, disk: &DiskNote) -> io::Result<(Option<[u32; 2]>, Option<Place>)> {
    let bytes = match fs::read(log) {
        Ok(bytes) => bytes,
        Err(err) if err.kind() == io::ErrorKind::NotFound => return Ok((None, None)),
        Err(err) => return Err(err),
    };
    let Some((header, commits)) = wal::scan(&bytes) else {
        return Ok((None, None));
    };
    let synced = File::open(log)?.sync_all();
    synced.inspect_err(|_| disk.has_failed())?;
    Ok((Some(header.salt), commits.last().map(|commit| commit.place)))
}
