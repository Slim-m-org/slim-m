// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The shared index beside a database: which commit other connections can see.

use std::ffi::{c_int, c_void};
use std::ptr;

use libsqlite3_sys::{SQLITE_ERROR, SQLITE_OK, SQLITE_READONLY, sqlite3_file};

use crate::wal::{FRAME_HEAD, HEADER, Place};

/// `WAL_WRITE_LOCK` in sqlite3.c, and `WalIndexHdr` at the front of the index, part of the format (sqlite.org/walformat.html).
pub const WRITE_LOCK: c_int = 0;
/// What a writer gets while there is no second place: at once, before it has written anything.
/// Not `SQLITE_BUSY`, which SQLite tries again for a while; the upper part is not one of SQLite's own.
pub const REFUSED: c_int = SQLITE_READONLY | 99 << 8;
const PAGE_SIZE: usize = 14;
const LAST_FRAME: usize = 16;
const LAST_SUM: usize = 24;
const SALT: usize = 32;
const INDEX_BLOCK: c_int = 32768;

/// The last commit that other connections can see.
pub fn visible(real: *mut sqlite3_file) -> Option<Place> {
    let mut block: *mut c_void = ptr::null_mut();
    let rc = real!(real, xShmMap, 0, INDEX_BLOCK, 0, &mut block);
    if rc != SQLITE_OK || block.is_null() {
        return None;
    }
    // SAFETY: the block is mapped as long as the file is open; only the holder of the write lock changes its front.
    let word = |at: usize| unsafe { ptr::read_volatile(block.cast::<u8>().add(at).cast::<u32>()) };
    // SAFETY: as above.
    let size = unsafe { ptr::read_volatile(block.cast::<u8>().add(PAGE_SIZE).cast::<u16>()) };
    let page = u64::from(size & 0xfe00) | u64::from(size & 1) << 16;
    Some(Place {
        salt: [SALT, SALT + 4].map(|at| u32::from_be(word(at))),
        end: HEADER + u64::from(word(LAST_FRAME)) * (FRAME_HEAD + page),
        sum: [LAST_SUM, LAST_SUM + 4].map(word),
    })
}
