// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Where SQLite puts what it sorts and does not keep. Building an index over a big table needs
//! room for all of its keys, and `/tmp` is a few MiB of memory in the server's container.
//!
//! SQLite removes each of these files as soon as it has opened it, and only its own user could
//! read one. Those of a plain database are plain; those of an encrypted one are encrypted
//! under a key that lives only in the connection.

use std::path::{Path, PathBuf};

use anyhow::Context;
use sqlx::sqlite::SqliteConnectOptions;
use sqlx::{AssertSqlSafe, ConnectOptions, Connection};

const FOLDER: &str = "sqlite-tmp";
/// `SQLITE_FULL`, which SQLite also reports of its temporary files.
const FULL: i32 = 13;

/// Uses a folder beside the database from now on, for every connection of this process. Without
/// one SQLite keeps to the system's folders, which is enough for a small database.
pub(super) async fn use_folder_beside(database: &Path) {
    let folder = beside(database);
    if let Err(error) = prepare(&folder).await {
        let folder = folder.display();
        tracing::warn!(error = format!("{error:#}"), %folder, "SQLite's temporary files stay in the system's folder");
    }
}

fn beside(database: &Path) -> PathBuf {
    database.with_file_name(FOLDER)
}

async fn prepare(folder: &Path) -> anyhow::Result<()> {
    make_empty(folder).with_context(|| format!("emptying {}", folder.display()))?;
    let path = folder.to_str().context("its path is not UTF-8")?;
    let quoted = path.replace('\'', "''");
    let mut first = SqliteConnectOptions::new()
        .filename(":memory:")
        .connect()
        .await?;
    // Deprecated for its danger beside other connections; none is open yet, and the C variable behind it takes unsafe code.
    let set = AssertSqlSafe(format!("PRAGMA temp_store_directory = '{quoted}'"));
    sqlx::query(set).execute(&mut first).await?;
    first.close().await?;
    Ok(())
}

/// Only files, and never the folder: a command-line tool may do this beside a running server,
/// whose own files here have no name any more.
fn make_empty(folder: &Path) -> std::io::Result<()> {
    std::fs::create_dir_all(folder)?;
    for entry in std::fs::read_dir(folder)? {
        let entry = entry?;
        if !entry.file_type()?.is_dir() {
            std::fs::remove_file(entry.path())?;
        }
    }
    Ok(())
}

/// Says in plain words what to do when `error` comes from a full disk.
pub(super) fn told_when_full(error: anyhow::Error, database: &str) -> anyhow::Error {
    let full = error.chain().any(|cause| {
        let known = cause.downcast_ref::<sqlx::Error>();
        let code = known.and_then(|error| error.as_database_error()?.code());
        code.and_then(|code| code.parse::<i32>().ok()) == Some(FULL)
    });
    if !full {
        return error;
    }
    let folder = Path::new(database).parent().unwrap_or(Path::new("."));
    error.context(format!(
        "the disk is full. Nothing is lost: free some space where {} is, up to twice the size of \
         the database for an update, and start the server again",
        folder.display()
    ))
}

#[cfg(test)]
mod tests {
    use sqlx::Row;

    use super::*;
    use crate::config::Config;

    /// One test, since the folder is the whole process's.
    #[tokio::test]
    async fn sorting_goes_beside_the_database_and_a_full_disk_is_named() {
        let dir = std::env::temp_dir().join(format!("slimm-scratch-{}", uuid::Uuid::now_v7()));
        let folder = dir.join(FOLDER);
        std::fs::create_dir_all(&folder).unwrap();
        std::fs::write(folder.join("etilqs_left"), b"from a crash").unwrap();
        let config = Config {
            database_path: dir.join("it's.db").to_str().unwrap().to_owned(),
            ..Config::default()
        };
        let pool = super::super::open(&config).await.unwrap();
        assert_eq!(std::fs::read_dir(&folder).unwrap().count(), 0);
        let used = sqlx::query("PRAGMA temp_store_directory");
        let used: String = used.fetch_one(&pool).await.unwrap().get(0);
        assert_eq!(Path::new(&used), folder);

        let mut one = pool.acquire().await.unwrap();
        sqlx::query("PRAGMA max_page_count = 1")
            .execute(&mut *one)
            .await
            .unwrap();
        let grown = "CREATE TABLE big AS SELECT zeroblob(9000000) AS b";
        let full = sqlx::query(grown).execute(&mut *one).await.unwrap_err();
        let said = told_when_full(full.into(), &config.database_path);
        let said = format!("{said:#}");
        assert!(
            said.starts_with("the disk is full. Nothing is lost"),
            "{said}"
        );
        drop(one);
        pool.close().await;
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
