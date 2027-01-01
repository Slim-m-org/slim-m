// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Opening a file through the layer, and what the layer keeps about each database.

use std::collections::HashMap;
use std::ffi::{CStr, OsStr, c_char, c_int};
use std::io;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::ptr;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use libsqlite3_sys::{
    SQLITE_CANTOPEN, SQLITE_ERROR, SQLITE_OK, SQLITE_OPEN_MAIN_DB, SQLITE_OPEN_WAL,
    sqlite3_database_file_object, sqlite3_file, sqlite3_uri_boolean, sqlite3_vfs,
};
use log_core::DbFile;

use super::{Kept, LAYER, Layer, Log, METHODS, Shared, files, real_of};

pub(super) unsafe extern "C" fn open(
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
    pub(super) fn file_at(&self, database: &Path) -> Option<DbFile> {
        let name = database.strip_prefix(&self.root).ok()?.to_str()?;
        DbFile::new(name).ok()
    }

    pub(super) fn files(&self) -> MutexGuard<'_, HashMap<DbFile, Arc<Shared>>> {
        self.files.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Checked before SQLite writes the first page of a database that is empty.
    pub(super) fn may_open(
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

    pub(super) fn join(&self, log: &Path, of: *mut sqlite3_file) -> io::Result<Log> {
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
