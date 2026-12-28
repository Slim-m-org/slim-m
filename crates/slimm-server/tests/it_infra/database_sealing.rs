// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The encrypted database (decision 0157): what lies on the disk, and what each wrong turn does.

use std::path::{Path, PathBuf};
use std::sync::Arc;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use slimm_server::config::Config;
use slimm_server::data_key::DataKey;
use slimm_server::db::cipher::{FileState, state_of};
use slimm_server::db::{self, key_change, sealing};
use slimm_server::module_runtime::{ModuleKeys, SqliteData, validate_data_schema};
use slimm_server::store::Store;
use sqlx::SqlitePool;

use crate::support::TestDirGuard;

const SECRET: &str = "marzipan-lighthouse";
const MARKS_KEY: [u8; 32] = [7; 32];

fn config(dir: &Path, key: &DataKey, sealing: bool) -> Config {
    Config {
        database_path: dir.join("slimm.db").to_str().unwrap().to_owned(),
        data_key: Some(key.to_base64()),
        // As a key read from a descriptor leaves it.
        data_key_fd: Some(3),
        database_sealing: sealing,
        ..Config::default()
    }
}

/// What the server does at a start.
async fn start(config: &Config) -> anyhow::Result<SqlitePool> {
    sealing::settle(config).await?;
    db::open(config).await
}

async fn write_secret(pool: &SqlitePool) {
    let store = Store::new(pool.clone());
    store.create_user("ada", SECRET).await.unwrap();
    for n in 0..200 {
        sqlx::query("INSERT INTO server_meta (key, value) VALUES (?, ?)")
            .bind(format!("filler-{n}"))
            .bind(SECRET.repeat(20))
            .execute(pool)
            .await
            .unwrap();
    }
    store.close().await;
}

async fn secrets(pool: &SqlitePool) -> i64 {
    let count = "SELECT count(*) FROM server_meta WHERE value LIKE 'marzipan-lighthouse%'";
    let rows: i64 = sqlx::query_scalar(count).fetch_one(pool).await.unwrap();
    let names = "SELECT count(*) FROM users WHERE display_name = 'marzipan-lighthouse'";
    rows + sqlx::query_scalar::<_, i64>(names)
        .fetch_one(pool)
        .await
        .unwrap()
}

fn files_under(dir: &Path) -> Vec<PathBuf> {
    let mut found = Vec::new();
    for entry in std::fs::read_dir(dir).unwrap() {
        let path = entry.unwrap().path();
        if path.is_dir() {
            found.extend(files_under(&path));
        } else {
            found.push(path);
        }
    }
    found
}

/// The files under `dir` in which `SECRET` or the plain header can be read, and how many there are.
fn readable_files(dir: &Path) -> (Vec<PathBuf>, usize) {
    let files = files_under(dir);
    let holds = |bytes: &[u8], word: &[u8]| bytes.windows(word.len()).any(|part| part == word);
    let readable = files.iter().filter(|path| {
        let bytes = std::fs::read(path).unwrap();
        holds(&bytes, SECRET.as_bytes()) || holds(&bytes, b"SQLite format 3")
    });
    (readable.cloned().collect(), files.len())
}

fn module_schema() -> slimm_server::module_runtime::DataSchema {
    let schema = serde_json::json!({
        "max_mb": 1,
    "tables": [{ "name": "marzipan_lighthouse", "columns": [{ "name": "points", "type": "int" }] }]
    });
    validate_data_schema(&schema).unwrap()
}

async fn make_module(dir: &Path, key: Option<&DataKey>) -> anyhow::Result<(), String> {
    let keys = key.map(|key| ModuleKeys::new(Arc::new(key.clone())));
    let files = SqliteData::new(dir.join("modules"), keys, tokio::runtime::Handle::current());
    files.apply_schema("scores", &module_schema()).await
}

#[tokio::test(flavor = "multi_thread")]
async fn a_new_encrypted_space_leaves_nothing_readable_on_the_disk() {
    let (dir, _guard) = TestDirGuard::new("slimm-sealed-new");
    let key = DataKey::ephemeral();
    let config = config(&dir, &key, true);
    let pool = start(&config).await.unwrap();
    write_secret(&pool).await;
    make_module(&dir, Some(&key)).await.unwrap();

    // While it runs, so the write-ahead logs are among the files.
    let (readable, all) = readable_files(&dir);
    assert_eq!(readable, Vec::<PathBuf>::new());
    assert!(all >= 4, "only {all} files were looked at");
    assert!(std::fs::metadata(dir.join("slimm.db-wal")).unwrap().len() > 0);

    pool.close().await;
    let pool = start(&config).await.unwrap();
    assert_eq!(secrets(&pool).await, 201);
}

#[tokio::test(flavor = "multi_thread")]
async fn every_connection_of_an_encrypted_space_waits_for_the_disk() {
    let (dir, _guard) = TestDirGuard::new("slimm-sealed-waits");
    let pool = start(&config(&dir, &DataKey::ephemeral(), true)).await;
    let pool = pool.unwrap();
    let mut held = Vec::new();
    for _ in 0..pool.options().get_max_connections() {
        let mut one = pool.acquire().await.unwrap();
        let waits: i64 = sqlx::query_scalar("PRAGMA synchronous")
            .fetch_one(&mut *one)
            .await
            .unwrap();
        assert_eq!(waits, 2);
        held.push(one);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_wrong_or_missing_key_is_refused_and_changes_nothing() {
    let (dir, _guard) = TestDirGuard::new("slimm-sealed-refuse");
    let key = DataKey::ephemeral();
    let right = config(&dir, &key, true);
    let pool = start(&right).await.unwrap();
    write_secret(&pool).await;
    pool.close().await;
    let before = std::fs::read(dir.join("slimm.db")).unwrap();

    for sealing in [true, false] {
        let wrong = config(&dir, &DataKey::ephemeral(), sealing);
        let asked = std::time::Instant::now();
        let said = format!("{:#}", start(&wrong).await.unwrap_err());
        assert!(said.contains("the data key does not open"), "{said}");
        assert!(asked.elapsed() < std::time::Duration::from_secs(5));

        let missing = Config {
            data_key: None,
            ..wrong
        };
        let said = format!("{:#}", start(&missing).await.unwrap_err());
        assert!(said.contains("there is no data key"), "{said}");
    }
    assert!(db::connect(&right).await.is_err());
    assert_eq!(std::fs::read(dir.join("slimm.db")).unwrap(), before);
    assert!(!dir.join("slimm-data.key").exists());
    assert_eq!(secrets(&start(&right).await.unwrap()).await, 201);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_key_beside_the_database_is_refused_for_encrypting_it() {
    let (dir, _guard) = TestDirGuard::new("slimm-sealed-beside");
    let key = DataKey::ephemeral();
    let beside = Config {
        data_key: None,
        ..config(&dir, &key, true)
    };
    for keyed in [false, true] {
        if keyed {
            std::fs::write(dir.join("slimm-data.key"), key.to_base64()).unwrap();
        }
        let said = format!("{:#}", start(&beside).await.unwrap_err());
        assert!(
            said.contains("not kept outside the data volume"),
            "{keyed}: {said}"
        );
    }
    assert_eq!(state_of(&dir.join("slimm.db")).unwrap(), FileState::Missing);
}

#[tokio::test]
async fn a_key_others_can_see_is_refused_for_encrypting() {
    use std::os::unix::fs::PermissionsExt;
    let (dir, _guard) = TestDirGuard::new("slimm-sealed-seen");
    let (keys, _guard) = TestDirGuard::new("slimm-sealed-seen-key");
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::create_dir_all(&keys).unwrap();
    let key = DataKey::ephemeral();
    let environment = Config {
        data_key_fd: None,
        ..config(&dir, &key, true)
    };
    let said = format!("{:#}", start(&environment).await.unwrap_err());
    assert!(said.contains("cannot come from SLIMM_DATA_KEY"), "{said}");

    let file = keys.join("key");
    std::fs::write(&file, key.to_base64()).unwrap();
    let from_file = Config {
        data_key: None,
        data_key_file: Some(file.to_str().unwrap().to_owned()),
        ..environment.clone()
    };
    let mode = |mode| std::fs::set_permissions(&file, PermissionsExt::from_mode(mode)).unwrap();
    mode(0o644);
    let said = format!("{:#}", start(&from_file).await.unwrap_err());
    assert!(said.contains("make it 0600"), "{said}");
    assert_eq!(state_of(&dir.join("slimm.db")).unwrap(), FileState::Missing);
    mode(0o600);
    start(&from_file).await.unwrap().close().await;
    let said = format!("{:#}", start(&environment).await.unwrap_err());
    assert!(said.contains("cannot come from SLIMM_DATA_KEY"), "{said}");
}

/// A plain Space with a module, closed as a stopped server leaves it.
async fn plain_space(dir: &Path, key: &DataKey) {
    let pool = start(&config(dir, key, false)).await.unwrap();
    write_secret(&pool).await;
    make_module(dir, None).await.unwrap();
    pool.close().await;
    assert!(!readable_files(dir).0.is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn an_existing_space_is_converted_once_and_can_go_back() {
    let (dir, _guard) = TestDirGuard::new("slimm-sealed-convert");
    let key = DataKey::ephemeral();
    plain_space(&dir, &key).await;
    // What a killed conversion can leave: a half-written copy and its journal.
    std::fs::write(dir.join("slimm.db.rewriting"), SECRET).unwrap();
    std::fs::write(dir.join("slimm.db.rewriting-journal"), SECRET).unwrap();

    let on = config(&dir, &key, true);
    let pool = start(&on).await.unwrap();
    assert_eq!(secrets(&pool).await, 201);
    assert_eq!(readable_files(&dir).0, Vec::<PathBuf>::new());
    make_module(&dir, Some(&key)).await.unwrap();
    pool.close().await;
    let module = dir.join("modules/scores.db");
    assert_eq!(state_of(&module).unwrap(), FileState::Sealed);

    // Turning the setting off never decrypts; the command does, once the setting is off.
    let off = config(&dir, &key, false);
    start(&off).await.unwrap().close().await;
    assert_eq!(state_of(&dir.join("slimm.db")).unwrap(), FileState::Sealed);
    assert!(sealing::unseal(&on).await.is_err());
    sealing::unseal(&off).await.unwrap();
    assert_eq!(state_of(&module).unwrap(), FileState::Plain);
    let pool = start(&off).await.unwrap();
    assert_eq!(secrets(&pool).await, 201);
    make_module(&dir, None).await.unwrap();
}

#[tokio::test(flavor = "multi_thread")]
async fn a_database_in_use_is_not_converted() {
    let (dir, _guard) = TestDirGuard::new("slimm-sealed-busy");
    let key = DataKey::ephemeral();
    plain_space(&dir, &key).await;
    let pool = db::connect(&config(&dir, &key, false)).await.unwrap();
    assert_eq!(secrets(&pool).await, 201);
    let refused = sealing::settle(&config(&dir, &key, true)).await;
    let said = format!("{:#}", refused.unwrap_err());
    assert!(said.contains("open in another process"), "{said}");
    assert_eq!(secrets(&pool).await, 201);
    assert!(!dir.join("slimm.db.rewriting").exists());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_changed_key_opens_everything_and_the_old_one_nothing() {
    let (dir, _guard) = TestDirGuard::new("slimm-sealed-change");
    let (old, new) = (DataKey::ephemeral(), DataKey::ephemeral());
    let before = config(&dir, &old, true);
    let pool = start(&before).await.unwrap();
    write_secret(&pool).await;
    make_module(&dir, Some(&old)).await.unwrap();
    let store = Store::new(pool.clone());
    let user = store.live_user_id_by_username("ada").await.unwrap();
    let user = user.unwrap();
    store.close().await;
    sqlx::query("INSERT INTO user_totp_factors (user_id, secret, created_at) VALUES (?, ?, 1)")
        .bind(user)
        .bind(old.seal(&user.to_string(), "JBSWY3DPEHPK3PXP").unwrap())
        .execute(&pool)
        .await
        .unwrap();
    let (relay, relay_key) = ("https://relay.example", "smr_the-key-of-this-server");
    let context = format!("push relay key {relay}");
    sqlx::query(
        "INSERT INTO push_relay_keys (relay_url, sealed_key, next_try_at) VALUES (?, ?, 1)",
    )
    .bind(relay)
    .bind(old.seal(&context, relay_key).unwrap())
    .execute(&pool)
    .await
    .unwrap();
    sqlx::query("INSERT INTO server_meta (key, value) VALUES ('join_marks_key', ?)")
        .bind(old.seal("join marks", &BASE64.encode(MARKS_KEY)).unwrap())
        .execute(&pool)
        .await
        .unwrap();
    slimm_server::identity::load_or_create(&pool).await.unwrap();
    assert!(
        slimm_server::identity::seed::seal(&pool, &old)
            .await
            .unwrap()
    );
    let seed = slimm_server::identity::seed::read_seed(&pool, &old)
        .await
        .unwrap();
    pool.close().await;
    let old_module = std::fs::read(dir.join("modules/scores.db")).unwrap();

    key_change::change(&before, &old, &new, false)
        .await
        .unwrap();
    assert!(start(&before).await.is_err());
    let after = config(&dir, &new, true);

    // A kill between the main file and the module's leaves the module's waiting; the start ends it.
    std::fs::rename(
        dir.join("modules/scores.db"),
        dir.join("modules/scores.db.newkey"),
    )
    .unwrap();
    std::fs::write(dir.join("modules/scores.db"), old_module).unwrap();
    let pool = start(&after).await.unwrap();
    assert_eq!(secrets(&pool).await, 201);
    make_module(&dir, Some(&new)).await.unwrap();
    let moved = slimm_server::identity::seed::read_seed(&pool, &new).await;
    assert_eq!(moved.unwrap(), seed);
    let store = Store::new(pool).with_data_key(new.clone());
    store.admit_data_key_for_tool().await.unwrap();
    let sealed: String = sqlx::query_scalar("SELECT secret FROM user_totp_factors")
        .fetch_one(&start(&after).await.unwrap())
        .await
        .unwrap();
    assert_eq!(
        new.open(&user.to_string(), &sealed).unwrap(),
        "JBSWY3DPEHPK3PXP"
    );
    let sealed: String = sqlx::query_scalar("SELECT sealed_key FROM push_relay_keys")
        .fetch_one(&start(&after).await.unwrap())
        .await
        .unwrap();
    assert_eq!(new.open(&context, &sealed).unwrap(), relay_key);
    let sealed: String =
        sqlx::query_scalar("SELECT value FROM server_meta WHERE key = 'join_marks_key'")
            .fetch_one(&start(&after).await.unwrap())
            .await
            .unwrap();
    assert_eq!(
        new.open("join marks", &sealed).unwrap(),
        BASE64.encode(MARKS_KEY)
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn the_backups_snapshot_is_encrypted_and_its_facts_tell_nothing_members_wrote() {
    let (dir, _guard) = TestDirGuard::new("slimm-sealed-snapshot");
    let key = DataKey::ephemeral();
    let config = config(&dir, &key, true);
    let pool = start(&config).await.unwrap();
    write_secret(&pool).await;
    // Long enough not to turn up by chance among ids and checksums.
    let name = "somebody-with-a-long-name";
    sqlx::query("UPDATE users SET avatar_updated_at = 5, username = ?")
        .bind(name)
        .execute(&pool)
        .await
        .unwrap();
    make_module(&dir, Some(&key)).await.unwrap();
    let into = dir.join("sealed-snapshot/one");
    db::snapshot::take(&config, &key, false, &into).unwrap();
    db::snapshot::take(&config, &key, true, &into).unwrap();

    let holds = |name: &str, word: &str| {
        let bytes = std::fs::read(into.join(name)).unwrap();
        bytes
            .windows(word.len())
            .any(|part| part == word.as_bytes())
    };
    for name in ["slimm.db", "slimm.db.facts", "scores.db"] {
        assert!(!holds(name, SECRET), "{name}");
    }
    assert!(!holds("slimm.db.facts", name));
    assert_eq!(
        state_of(&into.join("scores.db")).unwrap(),
        FileState::Sealed
    );
    let facts = format!("sqlite://{}?mode=ro", into.join("slimm.db.facts").display());
    let facts = SqlitePool::connect(&facts).await.unwrap();
    let counts: (i64, i64) = sqlx::query_as(
        "SELECT (SELECT count(*) FROM users), (SELECT max(version) FROM _sqlx_migrations)",
    )
    .fetch_one(&facts)
    .await
    .unwrap();
    assert!(counts.0 == 1 && counts.1 > 300, "{counts:?}");

    // A restore: the copy opens as the database, and the server signs everyone out when asked.
    let (restored, _guard) = TestDirGuard::new("slimm-sealed-restored");
    std::fs::create_dir_all(&restored).unwrap();
    std::fs::copy(into.join("slimm.db"), restored.join("slimm.db")).unwrap();
    std::fs::write(restored.join("revoke-sessions-at-start"), "").unwrap();
    let again = self::config(&restored, &key, true);
    let pool = start(&again).await.unwrap();
    assert_eq!(secrets(&pool).await, 201);
    db::restored::finish(&pool, Path::new(&again.database_path))
        .await
        .unwrap();
    assert!(!restored.join("revoke-sessions-at-start").exists());
}

/// The store opens connections of its own to read, to write, to fold the log and to judge, and
/// each needs the key.
#[tokio::test]
async fn whoever_holds_the_turn_can_read_an_encrypted_database() {
    let (dir, _guard) = TestDirGuard::new("slimm-sealed-turn");
    let config = config(&dir, &DataKey::ephemeral(), true);
    let pool = start(&config).await.unwrap();
    write_secret(&pool).await;

    let store = Store::new(pool.clone());
    // More than the log may hold before it is folded.
    let long = "x".repeat(6_000_000);
    store.create_user("cem", &long).await.unwrap();
    assert_eq!(store.member_count().await.unwrap(), 2);
    let turn = store.turn().await.unwrap();
    turn.store().ping().await.unwrap();
    let judge = turn.store().clone();
    assert_eq!(judge.member_count().await.unwrap(), 2);
    assert!(judge.create_user("ben", "Ben").await.is_err());
    drop(turn);

    let folded = async {
        let log = "PRAGMA wal_checkpoint(NOOP)";
        loop {
            let (_, pages, folded): (i64, i64, i64) =
                sqlx::query_as(log).fetch_one(&pool).await.unwrap();
            if pages > 1_000 && folded == pages {
                return;
            }
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
    };
    let folded = tokio::time::timeout(std::time::Duration::from_secs(20), folded);
    folded.await.expect("the log is not folded");
    store.close().await;
    pool.close().await;
}
