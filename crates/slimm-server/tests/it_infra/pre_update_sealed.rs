// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The copy before an update of an encrypted database (decisions 0157 and 0158): nobody can read it
//! without the key, and none that anybody can read outlives the encryption.

use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::time::{Duration, Instant};

use slimm_server::config::Config;
use slimm_server::data_key::DataKey;
use slimm_server::db::cipher::{DatabaseKey, FileState, small_pool, state_of};
use slimm_server::db::{self, key_change, sealing};
use sqlx::SqlitePool;
use sqlx::sqlite::SqliteConnectOptions;

use super::pre_update_copy::{copies, database_of_the_old_server, old_server, unfinished};
use crate::support::TestDirGuard;

const SECRET: &str = "marzipan-lighthouse";
const NEWEST: &str = "SELECT max(version) FROM _sqlx_migrations";

fn keyed(dir: &Path, key: &DataKey) -> Config {
    Config {
        database_path: dir.join("slimm.db").to_str().unwrap().to_owned(),
        data_key: Some(key.to_base64()),
        // As a key read from a descriptor leaves it.
        data_key_fd: Some(3),
        database_sealing: true,
        ..Config::default()
    }
}

async fn open_with(path: &Path, key: &DataKey) -> SqlitePool {
    let options = SqliteConnectOptions::new()
        .filename(path)
        .create_if_missing(true);
    let key = Some(DatabaseKey::main(key));
    small_pool(options, key).await.unwrap()
}

/// An encrypted database of the version before this one, still open so that its log stays.
async fn encrypted_old_server(dir: &Path, key: &DataKey) -> SqlitePool {
    std::fs::create_dir_all(dir).unwrap();
    let pool = open_with(&dir.join("slimm.db"), key).await;
    sqlx::raw_sql("PRAGMA journal_mode = WAL")
        .execute(&pool)
        .await
        .unwrap();
    old_server().await.run(&pool).await.unwrap();
    sqlx::query("INSERT INTO server_meta (key, value) VALUES ('said', ?)")
        .bind(SECRET)
        .execute(&pool)
        .await
        .unwrap();
    pool
}

async fn step(pool: &SqlitePool) -> i64 {
    sqlx::query_scalar(NEWEST).fetch_one(pool).await.unwrap()
}

fn in_folder(dir: &Path) -> Vec<PathBuf> {
    let entries = std::fs::read_dir(dir.join("pre-update"));
    let entries = entries.into_iter().flatten();
    entries.map(|entry| entry.unwrap().path()).collect()
}

fn nothing_is_readable(dir: &Path) {
    for path in in_folder(dir) {
        let bytes = std::fs::read(&path).unwrap();
        for word in [SECRET, "SQLite format 3", "CREATE TABLE"] {
            let found = bytes.windows(word.len()).any(|it| it == word.as_bytes());
            assert!(!found, "{word:?} is in {}", path.display());
        }
    }
}

async fn start(config: &Config) -> anyhow::Result<()> {
    sealing::settle(config).await?;
    db::open(config).await?.close().await;
    Ok(())
}

#[tokio::test(flavor = "multi_thread")]
async fn the_copy_of_an_encrypted_database_opens_with_its_key_and_not_without() {
    let (dir, _guard) = TestDirGuard::new("slimm-pre-update-sealed");
    let key = DataKey::ephemeral();
    let old = encrypted_old_server(&dir, &key).await;
    let before = step(&old).await;
    assert!(std::fs::metadata(dir.join("slimm.db-wal")).unwrap().len() > 0);

    start(&keyed(&dir, &key)).await.unwrap();
    old.close().await;

    let made = copies(&dir);
    assert_eq!((made.len(), in_folder(&dir).len()), (1, 1), "{made:?}");
    assert_eq!(state_of(&made[0]).unwrap(), FileState::Sealed);
    nothing_is_readable(&dir);
    let copy = open_with(&made[0], &key).await;
    assert_eq!(step(&copy).await, before);
    let said: String = sqlx::query_scalar("SELECT value FROM server_meta WHERE key = 'said'")
        .fetch_one(&copy)
        .await
        .unwrap();
    assert_eq!(said, SECRET);
    let sound: String = sqlx::query_scalar("PRAGMA integrity_check")
        .fetch_one(&copy)
        .await
        .unwrap();
    assert_eq!(sound, "ok");
    copy.close().await;
    let other = open_with(&made[0], &DataKey::ephemeral()).await;
    assert!(sqlx::query(NEWEST).fetch_one(&other).await.is_err());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_start_that_is_refused_as_older_copies_nothing() {
    let (dir, _guard) = TestDirGuard::new("slimm-pre-update-refused");
    let key = DataKey::ephemeral();
    let old = encrypted_old_server(&dir, &key).await;
    let person = "INSERT INTO users (id, username, display_name, password_hash, created_at) \
                  VALUES (x'01', 'ann', 'ann', '', 1)";
    sqlx::query(person).execute(&old).await.unwrap();
    let before = step(&old).await;
    let config = Config {
        migrate: Some("never".to_owned()),
        ..keyed(&dir, &key)
    };

    assert!(start(&config).await.is_err());

    assert!(!dir.join("pre-update").exists());
    assert_eq!(step(&old).await, before);
}

#[tokio::test(flavor = "multi_thread")]
async fn encrypting_deletes_every_copy_anybody_can_read_after_a_kill_too() {
    let (dir, _guard) = TestDirGuard::new("slimm-pre-update-converted");
    let plain = database_of_the_old_server(&dir).await;
    db::connect(&plain).await.unwrap().close().await;
    let readable = copies(&dir).remove(0);
    let content = std::fs::read(&readable).unwrap();
    // What sqlite3 leaves beside a copy somebody looked into, and a killed start of its own.
    let litter = |of: &Path| {
        std::fs::write(of, &content).unwrap();
        for end in ["-wal", "-shm", "-journal", ".partial", ".partial-wal"] {
            std::fs::write(format!("{}{end}", of.display()), &content).unwrap();
        }
    };
    litter(&readable);
    let key = DataKey::ephemeral();
    let config = keyed(&dir, &key);

    start(&config).await.unwrap();
    assert_eq!(in_folder(&dir), Vec::<PathBuf>::new());

    // A kill right after the encrypted database got its name leaves them; the next start does not.
    litter(&readable);
    let wrong = keyed(&dir, &DataKey::ephemeral());
    assert!(start(&wrong).await.is_err());
    assert!(readable.exists(), "deleted for a key that opens nothing");
    let own = dir.join("pre-update/slimm-step0001-for2-29990101T000000Z.db");
    std::fs::copy(&config.database_path, &own).unwrap();
    start(&config).await.unwrap();
    assert_eq!(in_folder(&dir), [own]);
}

/// Its beginning gone, a plain database looks like an encrypted one, and the copy may be all there is.
#[tokio::test(flavor = "multi_thread")]
async fn a_plain_database_keeps_its_copies_also_when_its_beginning_is_damaged() {
    let (dir, _guard) = TestDirGuard::new("slimm-pre-update-plain");
    let plain = database_of_the_old_server(&dir).await;
    db::connect(&plain).await.unwrap().close().await;
    let made = copies(&dir);
    assert_eq!(made.len(), 1);
    let sealing = keyed(&dir, &DataKey::ephemeral());
    let config = Config {
        database_sealing: false,
        ..sealing.clone()
    };

    start(&config).await.unwrap();
    assert_eq!(copies(&dir), made);

    let mut database = std::fs::read(&plain.database_path).unwrap();
    database[..100].fill(0x91);
    std::fs::write(&plain.database_path, &database).unwrap();
    for config in [config, sealing] {
        assert!(start(&config).await.is_err());
        assert_eq!(copies(&dir), made);
        assert!(std::fs::read(&plain.database_path).unwrap() == database);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_change_of_key_deletes_the_copies_and_one_that_fails_does_not() {
    let (dir, _guard) = TestDirGuard::new("slimm-pre-update-key");
    let (old_key, new_key) = (DataKey::ephemeral(), DataKey::ephemeral());
    let old = encrypted_old_server(&dir, &old_key).await;
    let config = keyed(&dir, &old_key);
    start(&config).await.unwrap();
    old.close().await;
    let pool = db::open(&config).await.unwrap();
    let lost = DataKey::ephemeral().seal_prefixed("msec1:", "module-setting:m:k", "word");
    let mut one = pool.acquire().await.unwrap();
    sqlx::raw_sql("PRAGMA foreign_keys = OFF")
        .execute(&mut *one)
        .await
        .unwrap();
    // Sealed under another key, which stops the change.
    sqlx::query("INSERT INTO module_settings VALUES ('m', 'k', ?, 1)")
        .bind(lost.unwrap())
        .execute(&mut *one)
        .await
        .unwrap();
    drop(one);
    pool.close().await;
    let made = copies(&dir);
    assert_eq!(made.len(), 1);

    let stopped = key_change::change(&config, &old_key, &new_key, false).await;
    assert!(stopped.is_err());
    assert_eq!(copies(&dir), made);

    let left = key_change::change(&config, &old_key, &new_key, true)
        .await
        .unwrap();
    assert_eq!(left.copies_gone, 1);
    assert_eq!(in_folder(&dir), Vec::<PathBuf>::new());
    start(&keyed(&dir, &new_key)).await.unwrap();
}

/// The new database is checked last, and until it is found good the old one stays with its key.
#[tokio::test(flavor = "multi_thread")]
async fn a_change_of_key_whose_new_database_is_not_sound_keeps_the_copies() {
    let (dir, _guard) = TestDirGuard::new("slimm-pre-update-unsound");
    let key = DataKey::ephemeral();
    let old = encrypted_old_server(&dir, &key).await;
    let config = keyed(&dir, &key);
    start(&config).await.unwrap();
    old.close().await;
    let made = copies(&dir);
    assert_eq!(made.len(), 1);
    let odd = open_with(&dir.join("slimm.db"), &key).await;
    sqlx::raw_sql(
        "PRAGMA ignore_check_constraints = ON; CREATE TABLE odd (n INTEGER CHECK (n < 5)); \
         INSERT INTO odd VALUES (9)",
    )
    .execute(&odd)
    .await
    .unwrap();
    odd.close().await;

    let stopped = key_change::change(&config, &key, &DataKey::ephemeral(), true).await;

    let why = format!("{:#}", stopped.unwrap_err());
    assert!(why.contains("is damaged"), "{why}");
    assert_eq!(copies(&dir), made);
    start(&config).await.unwrap();
}

/// The way a supervisor ends a server that takes too long, or a power cut.
#[tokio::test(flavor = "multi_thread")]
async fn a_kill_while_an_encrypted_database_is_copied_leaves_nothing_that_counts() {
    let (dir, _guard) = TestDirGuard::new("slimm-pre-update-sealed-killed");
    let (keys, _guard) = TestDirGuard::new("slimm-pre-update-sealed-killed-key");
    let key = DataKey::ephemeral();
    let key_file = super::pre_update_back::key_file(&keys, &key);
    let old = encrypted_old_server(&dir, &key).await;
    sqlx::query(
        "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 128) \
         INSERT INTO server_meta (key, value) SELECT 'big' || i, randomblob(1048576) FROM n",
    )
    .execute(&old)
    .await
    .unwrap();
    old.close().await;

    for signal in [libc::SIGTERM, libc::SIGKILL] {
        let mut server = tokio::process::Command::new(env!("CARGO_BIN_EXE_slimm-server"))
            .current_dir(&dir)
            .env_clear()
            .env("SLIMM_DATABASE_PATH", dir.join("slimm.db"))
            .env("SLIMM_DATABASE_SEALING", "on")
            .env("SLIMM_DATA_KEY_FILE", &key_file)
            .env("SLIMM_PORT", "0")
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .kill_on_drop(true)
            .spawn()
            .unwrap();
        let began = Instant::now();
        while !unfinished(&dir) && began.elapsed() < Duration::from_secs(60) {
            tokio::time::sleep(Duration::from_millis(1)).await;
        }
        let pid = libc::pid_t::try_from(server.id().unwrap()).unwrap();
        // SAFETY: a signal to a child that has not been waited for.
        assert_eq!(unsafe { libc::kill(pid, signal) }, 0);
        server.wait().await.unwrap();
        assert!(unfinished(&dir), "not stopped in the middle of its copy");
        assert_eq!(copies(&dir), Vec::<PathBuf>::new());
        nothing_is_readable(&dir);
    }

    start(&keyed(&dir, &key)).await.unwrap();
    let made = copies(&dir);
    assert_eq!((made.len(), in_folder(&dir).len()), (1, 1));
    assert_eq!(state_of(&made[0]).unwrap(), FileState::Sealed);
}
