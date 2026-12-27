// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One module's database file: creating it, and opening it with its key when it has one.

use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use sqlx::sqlite::{SqliteConnectOptions, SqliteConnection};
use sqlx::{ConnectOptions, Executor};

use crate::data_key::DataKey;
use crate::db::cipher::{self, DatabaseKey};

pub(super) const BUSY_TIMEOUT: Duration = Duration::from_secs(2);

/// Gives each module's file its own key, on a server whose database is encrypted.
#[derive(Clone)]
pub struct ModuleKeys(Arc<DataKey>);

impl ModuleKeys {
    pub fn new(key: Arc<DataKey>) -> Self {
        Self(key)
    }
}

pub(super) struct ModuleFile {
    pub(super) path: PathBuf,
    key: Option<DatabaseKey>,
}

impl ModuleFile {
    pub(super) fn new(path: PathBuf, module_id: &str, keys: Option<&ModuleKeys>) -> Self {
        let key = keys.map(|keys| DatabaseKey::module(&keys.0, module_id));
        Self { path, key }
    }

    pub(super) fn create_private(&self, dir: &Path) -> std::io::Result<()> {
        create_file_private(dir, &self.path)
    }

    pub(super) fn options(&self) -> SqliteConnectOptions {
        SqliteConnectOptions::new()
            .filename(&self.path)
            .create_if_missing(false)
            .busy_timeout(BUSY_TIMEOUT)
    }

    /// What every connection needs before its first statement: the key, then WAL mode, which
    /// refuses a file that is plain where it should be encrypted, or the other way round.
    pub(super) async fn prepare(&self, conn: &mut SqliteConnection) -> Result<(), sqlx::Error> {
        if let Some(key) = &self.key {
            cipher::unlock(conn, key).await?;
        }
        crate::db::index_file::keep_in_place(&self.path);
        conn.execute("PRAGMA journal_mode = WAL").await?;
        Ok(())
    }

    pub(super) async fn connect(&self) -> Result<SqliteConnection, sqlx::Error> {
        let mut conn = self.options().connect().await?;
        self.prepare(&mut conn).await?;
        Ok(conn)
    }
}

#[cfg(unix)]
fn create_file_private(dir: &Path, path: &Path) -> std::io::Result<()> {
    use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
    std::fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(dir)?;
    match std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(path)
    {
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => Ok(()),
        other => other.map(|_| ()),
    }
}

#[cfg(not(unix))]
fn create_file_private(dir: &Path, path: &Path) -> std::io::Result<()> {
    std::fs::create_dir_all(dir)?;
    std::fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(false)
        .open(path)
        .map(|_| ())
}
