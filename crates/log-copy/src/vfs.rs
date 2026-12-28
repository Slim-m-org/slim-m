// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! SQLite's own file layer, except for the log file.
//!
//! In WAL mode with `synchronous=FULL` SQLite syncs the log once per commit, and only after that
//! writes the commit into the shared index where other connections look (`walFrames` in sqlite3.c).
//! So the commit is handed over exactly there, and the
//! call returns when it is safe. It never reports a failure: a commit that cannot be settled ends
//! the process, and the next start settles it.
//!
//! The shared index gets its room before a commit is written, so that a full disk refuses the commit and nothing
//! else happens. SQLite can still give a commit up after that sync, for example for want of memory. The second
//! place has it then and this process would go on without it. So when SQLite gives
//! back the write lock and the index does not name the commit, the process ends, before anybody can
//! write or fold the log; the next start finds the commit in the log.
//!
//! The same call also syncs a new log's header and the log before a checkpoint; what tells them
//! apart is whether this connection has just written the last frame of a commit.

use std::collections::HashMap;
use std::ffi::{CStr, CString, OsStr, c_char, c_int, c_void};
use std::io;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::ptr;
use std::sync::{Arc, Mutex, MutexGuard, OnceLock, PoisonError};
use std::time::Instant;

use libsqlite3_sys::{
    SQLITE_CANTOPEN, SQLITE_ERROR, SQLITE_FCNTL_PERSIST_WAL, SQLITE_FCNTL_PRAGMA,
    SQLITE_IOERR_TRUNCATE, SQLITE_IOERR_WRITE, SQLITE_OK, SQLITE_OPEN_MAIN_DB, SQLITE_OPEN_WAL,
    SQLITE_SHM_EXCLUSIVE, SQLITE_SHM_LOCK, SQLITE_SHM_UNLOCK, sqlite3_database_file_object,
    sqlite3_file, sqlite3_io_methods, sqlite3_mprintf, sqlite3_uri_boolean, sqlite3_vfs,
    sqlite3_vfs_find, sqlite3_vfs_register,
};

use log_core::{DbFile, SpaceEvent};

use crate::notes::Follows;
use crate::space::{Settings, Space, end_process};
use crate::trace;
use crate::wal::{Header, Place};

/// Whether a writer would get [`REFUSED`] now.
pub fn refuses() -> bool {
    LAYER.get().is_some_and(|layer| layer.space.refuses())
}

/// Since when a commit waits for the second place, the one that does so longest.
pub fn held_up_since() -> Option<Instant> {
    held::longest()
}

struct Layer {
    real: *mut sqlite3_vfs,
    root: PathBuf,
    space: Arc<Space>,
    files: Mutex<HashMap<DbFile, Arc<Shared>>>,
}

// SAFETY: `real` is SQLite's default file layer, which lives as long as the process and is made for many threads.
unsafe impl Send for Layer {}
unsafe impl Sync for Layer {}

static LAYER: OnceLock<Layer> = OnceLock::new();

/// Our part of an open file; SQLite's own `sqlite3_file` for it follows directly behind.
#[repr(C)]
struct Kept {
    base: sqlite3_file,
    /// Set for a log below the root.
    log: *mut Log,
    /// A database file below the root.
    database: bool,
    /// For a database file: the open log of the same connection.
    its_log: *mut Log,
}

const KEPT: usize = size_of::<Kept>().next_multiple_of(16);

/// Brings the second place level with what lies below `root`, then registers the layer as `name`.
/// Once per process, before SQLite opens anything below `root`.
pub fn register(name: &str, root: &Path, settings: Settings, default: bool) -> io::Result<()> {
    let root = root.canonicalize()?;
    let (space, places) = Space::start(&root, settings)?;
    let shared = |(file, place): (DbFile, Place)| {
        let shared = Shared {
            path: root.join(file.as_str()),
            file: file.clone(),
            known: Mutex::new(Known {
                place: Some(place),
                noted: None,
            }),
        };
        (file, Arc::new(shared))
    };
    let files = Mutex::new(places.into_iter().map(shared).collect());
    // SAFETY: a null name asks for the default layer, whose struct SQLite never frees.
    let real = unsafe { sqlite3_vfs_find(ptr::null()) };
    let layer = Layer {
        real,
        root,
        space,
        files,
    };
    if real.is_null() || LAYER.set(layer).is_err() {
        return Err(io::Error::other("the file layer is registered already"));
    }
    let name = CString::new(name)?.into_raw();
    // SAFETY: `real` is valid. The copied functions do not look at the struct they are given, only xOpen does, and that one is ours.
    let rc = unsafe {
        let mut ours = ptr::read(real);
        ours.pNext = ptr::null_mut();
        ours.zName = name;
        ours.szOsFile += KEPT as c_int;
        ours.xOpen = Some(open);
        sqlite3_vfs_register(Box::into_raw(Box::new(ours)), c_int::from(default))
    };
    if rc == SQLITE_OK {
        Ok(())
    } else {
        Err(io::Error::other(format!("sqlite3_vfs_register: {rc}")))
    }
}

fn real_of(file: *mut sqlite3_file) -> *mut sqlite3_file {
    // SAFETY: SQLite allocated szOsFile bytes, KEPT for us and the rest for the real file.
    unsafe { file.cast::<u8>().add(KEPT).cast() }
}

/// Calls the real layer's method of an open file.
macro_rules! real {
    ($file:expr, $method:ident $(, $arg:expr)*) => {{
        let file: *mut sqlite3_file = $file;
        // SAFETY: the real file was opened by xOpen, and SQLite calls no method after xClose.
        #[allow(unused_unsafe)]
        unsafe {
            match (*(*file).pMethods).$method {
                Some(method) => method(file $(, $arg)*),
                None => SQLITE_ERROR,
            }
        }
    }};
}

mod files;
mod held;
mod index;
mod log;

pub use index::REFUSED;
use index::{WRITE_LOCK, visible};
use log::{Known, Log, Shared};

unsafe extern "C" fn open(
    _: *mut sqlite3_vfs,
    name: *const c_char,
    file: *mut sqlite3_file,
    flags: c_int,
    out: *mut c_int,
) -> c_int {
    let Some(layer) = LAYER.get() else {
        return SQLITE_CANTOPEN;
    };
    let kept = file.cast::<Kept>();
    let real = real_of(file);
    // SAFETY: SQLite hands over room for both structs; the real layer reads `name` as SQLite gave it.
    let rc = unsafe {
        let base = sqlite3_file {
            pMethods: ptr::null(),
        };
        let empty = Kept {
            base,
            log: ptr::null_mut(),
            database: false,
            its_log: ptr::null_mut(),
        };
        ptr::write(kept, empty);
        match (*layer.real).xOpen {
            Some(open) => open(layer.real, name, real, flags, out),
            None => SQLITE_CANTOPEN,
        }
    };
    if rc != SQLITE_OK {
        return rc;
    }
    let path = if name.is_null() {
        PathBuf::new()
    } else {
        // SAFETY: a name that is not null ends in a zero byte.
        PathBuf::from(OsStr::from_bytes(
            unsafe { CStr::from_ptr(name) }.to_bytes(),
        ))
    };
    let below = path.starts_with(&layer.root);
    if below
        && flags & SQLITE_OPEN_MAIN_DB != 0
        && let Err(err) = layer.may_open(&path, name, real)
    {
        say!("log-copy: {}: {err}", path.display());
        real!(real, xClose);
        return SQLITE_CANTOPEN;
    }
    // SAFETY: both structs are initialised now.
    unsafe {
        (*kept).database = below && flags & SQLITE_OPEN_MAIN_DB != 0;
        (*kept).base.pMethods = &METHODS;
    }
    if below && flags & SQLITE_OPEN_WAL != 0 {
        // SAFETY: SQLite opens a log only by the name it made for the main database file.
        let of = unsafe { sqlite3_database_file_object(name) };
        match layer.join(&path, of) {
            // SAFETY: both files belong to the connection that opens now.
            Ok(log) => unsafe {
                let log = Box::into_raw(Box::new(log));
                (*kept).log = log;
                (*(*log).of).its_log = log;
            },
            Err(err) => {
                say!("log-copy: {}: {err}", path.display());
                real!(real, xClose);
                // SAFETY: with no methods SQLite does not call xClose again.
                unsafe { (*kept).base.pMethods = ptr::null() };
                return SQLITE_CANTOPEN;
            }
        }
    }
    SQLITE_OK
}

impl Layer {
    fn file_at(&self, database: &Path) -> Option<DbFile> {
        let name = database.strip_prefix(&self.root).ok()?.to_str()?;
        DbFile::new(name).ok()
    }

    fn files(&self) -> MutexGuard<'_, HashMap<DbFile, Arc<Shared>>> {
        self.files.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Checked before SQLite writes the first page of a database that is empty.
    fn may_open(
        &self,
        path: &Path,
        name: *const c_char,
        real: *mut sqlite3_file,
    ) -> io::Result<()> {
        // SAFETY: SQLite makes the name of a main database so that this function can read it.
        if unsafe { sqlite3_uri_boolean(name, c"psow".as_ptr(), 1) } == 0 {
            let why = "psow=0 pads commits in a way that cannot be copied";
            return Err(io::Error::other(why));
        }
        let shared = self
            .file_at(path)
            .and_then(|file| self.files().get(&file).cloned());
        let is_there = shared.is_some_and(|shared| shared.known().place.is_some());
        if is_there && files::length(real)? == 0 {
            let why = "the file was deleted without telling the second place";
            return Err(io::Error::other(why));
        }
        Ok(())
    }

    fn join(&self, log: &Path, of: *mut sqlite3_file) -> io::Result<Log> {
        let name = log.to_string_lossy();
        let path = PathBuf::from(name.strip_suffix("-wal").unwrap_or(&name));
        let Some(file) = self.file_at(&path) else {
            let why = "only slimm.db and modules/<id>.db can have a second place";
            return Err(io::Error::other(why));
        };
        let mut files = self.files();
        let shared = files.entry(file.clone()).or_insert_with(|| {
            let known = Mutex::default();
            Arc::new(Shared { file, path, known })
        });
        Ok(Log {
            shared: Arc::clone(shared),
            of: of.cast(),
            handed_over: false,
            commit: None,
            unsynced: false,
            page: 0,
            is_only_header: false,
        })
    }
}

/// Once every database is closed and the notes of the sleep lie beside them: whether all of it is
/// safe in the second place. Without the layer there is nothing to wait for.
pub fn fall_asleep(limit: std::time::Duration) -> bool {
    LAYER
        .get()
        .is_none_or(|layer| layer.space.fall_asleep(limit))
}

/// Notes that a database is to be deleted and tells the second place, before it is. Returns when that is safe.
/// Nobody may have it open. Without the layer this does nothing.
pub fn gone(database: &Path) -> io::Result<()> {
    let Some(layer) = LAYER.get() else {
        return Ok(());
    };
    let parent = database.parent().and_then(|p| p.canonicalize().ok());
    let path = parent
        .zip(database.file_name())
        .map(|(p, name)| p.join(name));
    let Some(file) = path.and_then(|path| layer.file_at(&path)) else {
        return Ok(());
    };
    if !file.as_str().starts_with("modules/") {
        return Err(io::Error::other(format!("{file} is never deleted")));
    }
    wait_to_write();
    let known = layer.files().remove(&file);
    if known.is_some_and(|shared| shared.known().place.is_some()) {
        let at = layer.space.hand_over(SpaceEvent::Gone { file }, Vec::new());
        layer.space.wait(at);
    }
    Follows::remove(database)
}

unsafe extern "C" fn close(file: *mut sqlite3_file) -> c_int {
    let kept = file.cast::<Kept>();
    let rc = real!(real_of(file), xClose);
    // SAFETY: `log` came from Box::into_raw and is taken back once.
    unsafe {
        if !(*kept).log.is_null() {
            let log = Box::from_raw((*kept).log);
            // SAFETY: SQLite closes a connection's log before its database file.
            (*log.of).its_log = ptr::null_mut();
            (*kept).log = ptr::null_mut();
        }
    }
    rc
}

/// SAFETY: `file` is one of ours, and SQLite uses one connection's files from one thread at a time.
unsafe fn log_of<'a>(file: *mut sqlite3_file) -> Option<&'a mut Log> {
    unsafe { (*file.cast::<Kept>()).log.as_mut() }
}

fn wait_to_write() {
    if let Some(layer) = LAYER.get() {
        layer.space.wait_to_write();
    }
}

unsafe extern "C" fn write(
    file: *mut sqlite3_file,
    bytes: *const c_void,
    amount: c_int,
    at: i64,
) -> c_int {
    wait_to_write();
    let Some(log) = (unsafe { log_of(file) }) else {
        return real!(real_of(file), xWrite, bytes, amount, at);
    };
    // SAFETY: SQLite passes `amount` readable bytes.
    let written: &[u8] = unsafe { std::slice::from_raw_parts(bytes.cast(), amount as usize) };
    if at == 0
        && let Some(header) = Header::read(written)
        && let Err(err) = log.note(Some(header.salt))
    {
        say!(
            "log-copy: {}: the note of a new log: {err}",
            log.shared.file
        );
        return SQLITE_IOERR_WRITE;
    }
    let commit = log.commit.take();
    if let Some(frame) = log.ends_commit(written, at as u64, real_of(file)) {
        // SAFETY: the database file of a connection stays open longer than its log.
        let rc = index::take_room(real_of(log.of.cast()), frame);
        if rc != SQLITE_OK {
            log.unsynced = false;
            return rc;
        }
    }
    let mut size = -1;
    let rc = real!(real_of(file), xFileSize, &raw mut size);
    log.is_only_header = rc == SQLITE_OK && at == 0 && size == 0;
    let rc = real!(real_of(file), xWrite, bytes, amount, at);
    if rc == SQLITE_OK {
        log.commit = log.commit_after(commit, written, at as u64, real_of(file));
    } else {
        // SQLite gives the transaction up before anybody has it.
        log.unsynced = false;
    }
    rc
}

unsafe extern "C" fn truncate(file: *mut sqlite3_file, size: i64) -> c_int {
    wait_to_write();
    if size == 0
        && let Some(log) = unsafe { log_of(file) }
        && let Err(err) = log.note(None)
    {
        say!(
            "log-copy: {}: the note of an empty log: {err}",
            log.shared.file
        );
        return SQLITE_IOERR_TRUNCATE;
    }
    real!(real_of(file), xTruncate, size)
}

unsafe extern "C" fn sync(file: *mut sqlite3_file, flags: c_int) -> c_int {
    let real = real_of(file);
    // SAFETY: the log of this connection is open as long as the pointer is there.
    let (log, its_log) = unsafe { (log_of(file), (*file.cast::<Kept>()).its_log.as_ref()) };
    let commit = log.as_ref().is_some_and(|log| log.unsynced);
    if log.as_ref().is_some_and(|log| log.is_only_header) {
        return SQLITE_OK;
    }
    let Some(log) = log.filter(|_| commit) else {
        let began = Instant::now();
        let rc = real!(real, xSync, flags);
        trace::took(began, || "a sync that is no commit".into());
        // The kernel may have dropped the pages and call the next sync a success.
        let ours = unsafe { log_of(file) }.map(|log| &*log).or(its_log);
        if rc != SQLITE_OK
            && let Some(log) = ours
        {
            if let Some(layer) = LAYER.get() {
                layer.space.sync_failed();
            }
            end_process(&format!("{}: a sync failed", log.shared.file));
        }
        return rc;
    };
    log.unsynced = false;
    let settled = match log.commit.take() {
        Some(end) => log.settle(real, end),
        None => Err(io::Error::other("a commit of an unknown shape")),
    };
    if let Err(err) = settled {
        end_process(&format!("{}: {err}", log.shared.file));
    }
    SQLITE_OK
}

unsafe extern "C" fn file_control(file: *mut sqlite3_file, op: c_int, arg: *mut c_void) -> c_int {
    // SAFETY: for this op `arg` is an array of result, name and value (sqlite3.h, SQLITE_FCNTL_PRAGMA).
    unsafe {
        if op == SQLITE_FCNTL_PERSIST_WAL && (*file.cast::<Kept>()).database {
            // A deleted log would take its last mark with it.
            *arg.cast::<c_int>() = 1;
            return SQLITE_OK;
        }
        if op == SQLITE_FCNTL_PRAGMA && (*file.cast::<Kept>()).database {
            let words = arg.cast::<*mut c_char>();
            let (name, value) = (*words.add(1), *words.add(2));
            if !value.is_null() {
                let name = CStr::from_ptr(name).to_bytes().to_ascii_lowercase();
                let value = CStr::from_ptr(value).to_bytes().to_ascii_lowercase();
                if name == b"synchronous" {
                    // Below FULL no commit would ask the copy. The text also names the column, without which sqlx panics.
                    *words = sqlite3_mprintf(c"full".as_ptr());
                    return SQLITE_OK;
                }
                if name == b"journal_mode" && value != b"wal" {
                    *words = sqlite3_mprintf(c"a copied database stays in WAL mode".as_ptr());
                    return SQLITE_ERROR;
                }
                if name == b"locking_mode" && value != b"normal" {
                    // Exclusive mode never gives back the write lock, where a commit that was given up shows.
                    *words = sqlite3_mprintf(c"a copied database stays shared".as_ptr());
                    return SQLITE_ERROR;
                }
            }
        }
    }
    real!(real_of(file), xFileControl, op, arg)
}

/// Methods that only pass on.
macro_rules! pass {
    ($($name:ident = $method:ident($($arg:ident: $kind:ty),*);)*) => {
        $(unsafe extern "C" fn $name(file: *mut sqlite3_file $(, $arg: $kind)*) -> c_int {
            real!(real_of(file), $method $(, $arg)*)
        })*
    };
}

pass! {
    read_file = xRead(to: *mut c_void, amount: c_int, at: i64);
    file_size = xFileSize(size: *mut i64);
    lock = xLock(level: c_int);
    unlock = xUnlock(level: c_int);
    check_reserved = xCheckReservedLock(out: *mut c_int);
    sector_size = xSectorSize();
    characteristics = xDeviceCharacteristics();
    shm_map = xShmMap(page: c_int, size: c_int, extend: c_int, out: *mut *mut c_void);
    shm_unmap = xShmUnmap(delete: c_int);
    fetch = xFetch(at: i64, amount: c_int, out: *mut *mut c_void);
    unfetch = xUnfetch(at: i64, page: *mut c_void);
}

unsafe extern "C" fn shm_lock(
    file: *mut sqlite3_file,
    offset: c_int,
    n: c_int,
    flags: c_int,
) -> c_int {
    let real = real_of(file);
    if offset == WRITE_LOCK && flags == SQLITE_SHM_UNLOCK | SQLITE_SHM_EXCLUSIVE {
        // SAFETY: as in `sync`.
        if let Some(log) = unsafe { (*file.cast::<Kept>()).its_log.as_mut() }
            && std::mem::take(&mut log.handed_over)
        {
            let file = log.shared.file.clone();
            match (LAYER.get(), visible(real)) {
                (Some(layer), Some(shown)) => layer.space.unlocked(file, shown.mark()),
                _ => end_process(&format!("{file}: the shared index cannot be read")),
            }
        }
    }
    if offset == WRITE_LOCK && flags == SQLITE_SHM_LOCK | SQLITE_SHM_EXCLUSIVE {
        // SAFETY: as in `sync`.
        let copied = unsafe { (*file.cast::<Kept>()).database };
        if copied && refuses() {
            return REFUSED;
        }
    }
    real!(real, xShmLock, offset, n, flags)
}

unsafe extern "C" fn shm_barrier(file: *mut sqlite3_file) {
    let file = real_of(file);
    // SAFETY: as in `real!`; this method returns nothing.
    unsafe {
        if let Some(barrier) = (*(*file).pMethods).xShmBarrier {
            barrier(file);
        }
    }
}

static METHODS: sqlite3_io_methods = sqlite3_io_methods {
    iVersion: 3,
    xClose: Some(close),
    xRead: Some(read_file),
    xWrite: Some(write),
    xTruncate: Some(truncate),
    xSync: Some(sync),
    xFileSize: Some(file_size),
    xLock: Some(lock),
    xUnlock: Some(unlock),
    xCheckReservedLock: Some(check_reserved),
    xFileControl: Some(file_control),
    xSectorSize: Some(sector_size),
    xDeviceCharacteristics: Some(characteristics),
    xShmMap: Some(shm_map),
    xShmLock: Some(shm_lock),
    xShmBarrier: Some(shm_barrier),
    xShmUnmap: Some(shm_unmap),
    xFetch: Some(fetch),
    xUnfetch: Some(unfetch),
};
