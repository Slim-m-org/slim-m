// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The key of an encrypted database file, and how one is told from a plain one.
//!
//! The engine is SQLite3 Multiple Ciphers with ChaCha20-Poly1305 on every page (decision 0157).
//! A key goes in through the C API and never as a statement, because sqlx logs statements.

use std::ffi::{CStr, c_int};
use std::io::Read;
use std::path::Path;

use sqlx::SqlitePool;
use sqlx::sqlite::{SqliteConnectOptions, SqliteConnection, SqlitePoolOptions};
use zeroize::{Zeroize, Zeroizing};

use crate::data_key::DataKey;

const MAIN_INFO: &[u8] = b"slim-m database v1";
const MODULE_INFO: &[u8] = b"slim-m module database v1\n";
/// How every plain SQLite file begins; an encrypted one begins with a random salt.
const PLAIN_HEADER: &[u8; 16] = b"SQLite format 3\0";

/// The key of one database file, derived from the data key and wiped when dropped. Not `Debug`, so it cannot reach a log.
#[derive(Clone, PartialEq, Eq)]
pub struct DatabaseKey([u8; 32]);

impl Drop for DatabaseKey {
    fn drop(&mut self) {
        self.0.zeroize();
    }
}

impl DatabaseKey {
    pub fn main(key: &DataKey) -> Self {
        Self(key.subkey(MAIN_INFO))
    }

    pub fn module(key: &DataKey, module_id: &str) -> Self {
        Self(key.subkey(&[MODULE_INFO, module_id.as_bytes()].concat()))
    }

    /// The engine's form for 32 random bytes, which skips its password stretching.
    pub(super) fn raw_form(&self) -> Zeroizing<String> {
        let hex = Zeroizing::new(crate::media::to_hex(&self.0));
        let mut raw = Zeroizing::new(String::with_capacity(4 + hex.len()));
        raw.push_str("raw:");
        raw.push_str(&hex);
        raw
    }
}

/// What a database file holds, read from its first bytes and not from any setting.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FileState {
    /// No file, or an empty one: SQLite would start a new database there.
    Missing,
    Plain,
    Sealed,
}

/// Only for a file this process does not have open: closing a descriptor drops every lock the
/// process holds on the file, SQLite's too. [`is_encrypted`] answers for an open one.
pub fn state_of(path: &Path) -> std::io::Result<FileState> {
    let mut header = Vec::with_capacity(PLAIN_HEADER.len());
    match std::fs::File::open(path) {
        Ok(file) => file
            .take(PLAIN_HEADER.len() as u64)
            .read_to_end(&mut header)?,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            return Ok(FileState::Missing);
        }
        Err(error) => return Err(error),
    };
    Ok(match header.as_slice() {
        [] => FileState::Missing,
        header if header == PLAIN_HEADER => FileState::Plain,
        _ => FileState::Sealed,
    })
}

/// Whether the open database of `pool` is encrypted, by the engine's word.
pub async fn is_encrypted(pool: &SqlitePool) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar("SELECT sqlite3mc_codec_data('cipher_salt') IS NOT NULL")
        .fetch_one(pool)
        .await
}

/// Gives `conn` its key. Must come before anything that reads the file, `journal_mode` included.
pub async fn unlock(conn: &mut SqliteConnection, key: &DatabaseKey) -> Result<(), sqlx::Error> {
    let mut handle = conn.lock_handle().await?;
    // SAFETY: the lock gives exclusive use of an open connection until it is dropped.
    let code = unsafe { set_key(handle.as_raw_handle().as_ptr(), key) };
    if code == libsqlite3_sys::SQLITE_OK {
        return Ok(());
    }
    let reason = format!("the database key was not taken: {}", describe(code));
    Err(sqlx::Error::Configuration(reason.into()))
}

/// One connection, unlocked with the key an encrypted file needs.
pub async fn small_pool(
    options: SqliteConnectOptions,
    file_key: Option<DatabaseKey>,
) -> Result<SqlitePool, sqlx::Error> {
    SqlitePoolOptions::new()
        .max_connections(1)
        .after_connect(move |conn, _| {
            let file_key = file_key.clone();
            Box::pin(async move {
                match &file_key {
                    Some(key) => unlock(conn, key).await,
                    None => Ok(()),
                }
            })
        })
        .connect_with(options)
        .await
}

/// # Safety
/// `db` must be an open connection nobody else is using.
pub(super) unsafe fn set_key(db: *mut libsqlite3_sys::sqlite3, key: &DatabaseKey) -> c_int {
    let raw = key.raw_form();
    let length = c_int::try_from(raw.len()).expect("a key is 68 bytes");
    // SAFETY: the caller vouches for `db`; the engine copies the key before it returns.
    unsafe { libsqlite3_sys::sqlite3_key_v2(db, c"main".as_ptr(), raw.as_ptr().cast(), length) }
}

/// SQLite's own words for a result code. Its longer messages can quote a file name with a key in it.
pub(super) fn describe(code: c_int) -> String {
    // SAFETY: sqlite3_errstr returns a static string for every code.
    let text = unsafe { CStr::from_ptr(libsqlite3_sys::sqlite3_errstr(code)) };
    format!("{} ({code})", text.to_string_lossy())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_file_gets_a_key_of_its_own() {
        let data = DataKey::from_bytes([7; 32]);
        let keys = [
            DatabaseKey::main(&data),
            DatabaseKey::module(&data, "notes"),
            DatabaseKey::module(&data, "polls"),
            DatabaseKey::main(&DataKey::from_bytes([8; 32])),
        ];
        for (at, key) in keys.iter().enumerate() {
            assert!(!keys[at + 1..].contains(key));
        }
        assert!(DatabaseKey::main(&data) == keys[0]);
    }

    /// Changing how the key is derived would lock every encrypted Space out of its database.
    #[test]
    fn the_derivation_never_changes() {
        let data = DataKey::from_bytes(std::array::from_fn(|i| i as u8));
        assert_eq!(DatabaseKey::main(&data).raw_form().as_str(), MAIN_VECTOR);
        assert_eq!(
            DatabaseKey::module(&data, "notes").raw_form().as_str(),
            NOTES_VECTOR
        );
    }

    const MAIN_VECTOR: &str =
        "raw:4eba427b2359b459aa2872a206298374bd4cd7234e050b40b8759e23cddcf636";
    const NOTES_VECTOR: &str =
        "raw:f6673282b1a8109a72a6eeebcef9f486088ad0e19b23f7721b4ac6bf2681e52f";
}
