// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The home's files, read through SQLite's own layer.

use std::ffi::{CString, c_int};
use std::io;
use std::os::unix::ffi::OsStrExt;
use std::path::Path;
use std::ptr;

use libsqlite3_sys::{
    SQLITE_ERROR, SQLITE_OK, SQLITE_OPEN_MAIN_DB, SQLITE_OPEN_READONLY, SQLITE_SYNC_NORMAL,
    sqlite3_file,
};

use super::LAYER;

pub(super) fn read(file: *mut sqlite3_file, from: u64, to: u64) -> io::Result<Vec<u8>> {
    let mut bytes = vec![0; to.saturating_sub(from) as usize];
    let mut at = from;
    for part in bytes.chunks_mut(1 << 24) {
        let length = part.len();
        let rc = real!(
            file,
            xRead,
            part.as_mut_ptr().cast(),
            length as c_int,
            at as i64
        );
        if rc != SQLITE_OK {
            return Err(io::Error::other(format!("xRead: {rc}")));
        }
        at += length as u64;
    }
    Ok(bytes)
}

pub(super) fn length(file: *mut sqlite3_file) -> io::Result<u64> {
    let mut length = 0;
    match real!(file, xFileSize, &mut length) {
        SQLITE_OK => Ok(length as u64),
        rc => Err(io::Error::other(format!("xFileSize: {rc}"))),
    }
}

/// Through SQLite's layer: opening and closing the file ourselves would drop every lock this process has on it.
pub(super) fn whole(database: &Path) -> io::Result<Vec<u8>> {
    let layer = LAYER.get().ok_or(io::ErrorKind::NotFound)?;
    let name = CString::new(database.as_os_str().as_bytes())?;
    // SAFETY: room as the real layer asks for, aligned to 16; `name` outlives the file.
    unsafe {
        let words = ((*layer.real).szOsFile as usize).div_ceil(16);
        let mut room = vec![0u128; words];
        let file: *mut sqlite3_file = room.as_mut_ptr().cast();
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_MAIN_DB;
        let open = (*layer.real).xOpen.ok_or(io::ErrorKind::Unsupported)?;
        let rc = open(layer.real, name.as_ptr(), file, flags, ptr::null_mut());
        if rc != SQLITE_OK {
            return Err(io::Error::other(format!("xOpen of the database: {rc}")));
        }
        let bytes = length(file).and_then(|end| read(file, 0, end));
        real!(file, xClose);
        bytes
    }
}

pub(super) fn sync(file: *mut sqlite3_file) -> io::Result<()> {
    match real!(file, xSync, SQLITE_SYNC_NORMAL) {
        SQLITE_OK => Ok(()),
        rc => Err(io::Error::other(format!("xSync: {rc}"))),
    }
}
