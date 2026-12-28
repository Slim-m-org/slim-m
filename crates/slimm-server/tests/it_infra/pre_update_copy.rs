// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! An update copies the database before its new steps, so that the version before can have it back.

use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::time::{Duration, Instant};

use slimm_server::config::Config;
use slimm_server::db;
use sqlx::SqlitePool;
use sqlx::migrate::{MigrateError, Migrator};
use sqlx::sqlite::SqliteConnectOptions;

use crate::support;

/// The version before this one: every step but the newest.
pub async fn old_server() -> Migrator {
    let mut old = Migrator::new(Path::new("./migrations")).await.unwrap();
    let newest = old.iter().map(|m| m.version).max().unwrap();
    old.migrations = old.iter().filter(|m| m.version < newest).cloned().collect();
    old
}

async fn open_plain(path: &Path) -> SqlitePool {
    let options = SqliteConnectOptions::new()
        .filename(path)
        .create_if_missing(true);
    SqlitePool::connect_with(options).await.unwrap()
}

pub async fn database_of_the_old_server(dir: &Path) -> Config {
    std::fs::create_dir_all(dir).unwrap();
    let path = dir.join("slimm.db");
    let pool = open_plain(&path).await;
    old_server().await.run(&pool).await.unwrap();
    sqlx::query("CREATE TABLE marker (said TEXT); INSERT INTO marker VALUES ('before')")
        .execute(&pool)
        .await
        .unwrap();
    pool.close().await;
    Config {
        database_path: path.to_str().unwrap().to_owned(),
        ..Config::default()
    }
}

pub fn copies(dir: &Path) -> Vec<PathBuf> {
    let Ok(entries) = std::fs::read_dir(dir.join("pre-update")) else {
        return Vec::new();
    };
    let mut found: Vec<PathBuf> = entries.map(|entry| entry.unwrap().path()).collect();
    found.retain(|path| path.extension().is_some_and(|ext| ext == "db"));
    found.sort();
    found
}

#[tokio::test]
async fn the_copy_takes_an_updated_server_back_to_the_version_before() {
    let (dir, _guard) = support::TestDirGuard::new("slimm-pre-update");
    let config = database_of_the_old_server(&dir).await;

    let (log, logging) = support::log_capture::capture();
    db::connect(&config).await.unwrap().close().await;
    drop(logging);

    let path = Path::new(&config.database_path);
    let pool = open_plain(path).await;
    let refused = old_server().await.run(&pool).await.unwrap_err();
    assert!(
        matches!(refused, MigrateError::VersionMissing(_)),
        "{refused:?}"
    );
    pool.close().await;

    let made = copies(&dir);
    assert_eq!(made.len(), 1, "no copy to go back with: {made:?}");
    let way_back = format!("restore --force --db-snapshot {}", made[0].display());
    assert!(log.text().contains(&way_back), "{}", log.text());
    for suffix in ["", "-wal", "-shm"] {
        let _ = std::fs::remove_file(format!("{}{suffix}", config.database_path));
    }
    std::fs::copy(&made[0], path).unwrap();
    let pool = open_plain(path).await;
    old_server().await.run(&pool).await.unwrap();
    let said: String = sqlx::query_scalar("SELECT said FROM marker")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(said, "before");
}

/// Litestream reads all the time, so the log cannot be emptied before the copy.
#[tokio::test]
async fn what_only_the_log_holds_is_in_the_copy_and_search_finds_it_there() {
    let (dir, _guard) = support::TestDirGuard::new("slimm-pre-update-log");
    let config = database_of_the_old_server(&dir).await;
    let old = open_plain(Path::new(&config.database_path)).await;
    let mut reader = old.acquire().await.unwrap();
    for statement in [
        "PRAGMA journal_mode = WAL",
        "BEGIN",
        "SELECT count(*) FROM messages",
    ] {
        sqlx::raw_sql(statement)
            .execute(&mut *reader)
            .await
            .unwrap();
    }
    let mut writer = old.acquire().await.unwrap();
    for statement in [
        "PRAGMA foreign_keys = OFF",
        "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 3000) \
         INSERT INTO messages (id, channel_id, author_id, seq, content, created_at) \
         SELECT randomblob(16), x'01', x'02', i, 'word' || i, i FROM n",
        "DELETE FROM messages WHERE seq % 3 = 0",
    ] {
        sqlx::raw_sql(statement)
            .execute(&mut *writer)
            .await
            .unwrap();
    }
    drop(writer);

    db::connect(&config).await.unwrap().close().await;
    drop(reader);

    let made = copies(&dir);
    let beside = std::fs::read_dir(dir.join("pre-update")).unwrap().count();
    assert_eq!((made.len(), beside), (1, 1), "the copy is not one file");
    let copy = open_plain(&made[0]).await;
    let found = "SELECT m.content FROM messages_fts f JOIN messages m ON m.fts_rowid = f.rowid \
                 WHERE messages_fts MATCH 'word2999'";
    let found: Vec<String> = sqlx::query_scalar(found).fetch_all(&copy).await.unwrap();
    assert_eq!(found, ["word2999"]);
    let sound: String = sqlx::query_scalar("PRAGMA integrity_check")
        .fetch_one(&copy)
        .await
        .unwrap();
    assert_eq!(sound, "ok");
}

#[tokio::test]
async fn a_new_database_and_a_second_start_make_no_copy() {
    let (dir, _guard) = support::TestDirGuard::new("slimm-pre-update-new");
    let fresh = Config {
        database_path: dir.join("slimm.db").to_str().unwrap().to_owned(),
        ..Config::default()
    };
    db::connect(&fresh).await.unwrap().close().await;
    db::connect(&fresh).await.unwrap().close().await;
    assert_eq!(copies(&dir), Vec::<PathBuf>::new());

    let (dir, _guard) = support::TestDirGuard::new("slimm-pre-update-twice");
    let config = database_of_the_old_server(&dir).await;
    db::connect(&config).await.unwrap().close().await;
    let first = copies(&dir);
    db::connect(&config).await.unwrap().close().await;
    assert_eq!(first.len(), 1);
    assert_eq!(copies(&dir), first);
}

/// The copy under its unfinished name, once the server has begun it.
pub fn unfinished(dir: &Path) -> bool {
    let entries = std::fs::read_dir(dir.join("pre-update"))
        .into_iter()
        .flatten();
    let name = |entry: std::io::Result<std::fs::DirEntry>| entry.unwrap().file_name();
    entries
        .map(name)
        .any(|name| name.to_string_lossy().ends_with(".partial"))
}

#[tokio::test]
async fn a_server_killed_while_copying_leaves_nothing_that_counts() {
    let (dir, _guard) = support::TestDirGuard::new("slimm-pre-update-killed");
    let config = database_of_the_old_server(&dir).await;
    let pool = open_plain(Path::new(&config.database_path)).await;
    sqlx::query(
        "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 128) \
         INSERT INTO marker SELECT randomblob(1048576) FROM n",
    )
    .execute(&pool)
    .await
    .unwrap();
    pool.close().await;

    let mut server = tokio::process::Command::new(env!("CARGO_BIN_EXE_slimm-server"))
        .current_dir(&dir)
        .env("SLIMM_DATABASE_PATH", &config.database_path)
        .env("SLIMM_PORT", "0")
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    let began = Instant::now();
    while !unfinished(&dir) && began.elapsed() < Duration::from_secs(60) {
        tokio::time::sleep(Duration::from_millis(1)).await;
    }
    server.kill().await.unwrap();
    assert!(
        unfinished(&dir),
        "the server was not stopped in the middle of its copy"
    );
    assert_eq!(copies(&dir), Vec::<PathBuf>::new());

    db::connect(&config).await.unwrap().close().await;

    assert!(!unfinished(&dir));
    assert_eq!(copies(&dir).len(), 1);
}
