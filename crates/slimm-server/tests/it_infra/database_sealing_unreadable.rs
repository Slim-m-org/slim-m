// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One damaged file or value of an encrypted Space costs itself and nothing else (decision 0157).

use std::path::Path;

use slimm_server::config::Config;
use slimm_server::data_key::DataKey;
use slimm_server::data_key::source::KeySource;
use slimm_server::db::cipher::{FileState, state_of};
use slimm_server::db::{self, key_change, sealing};
use slimm_server::module_runtime::{ModuleKeys, SqliteData, validate_data_schema};
use slimm_server::store::{KeyOrigin, Store};

use crate::support::TestDirGuard;

fn config(dir: &Path, key: &DataKey, sealing: bool) -> Config {
    Config {
        database_path: dir.join("slimm.db").to_str().unwrap().to_owned(),
        data_key: Some(key.to_base64()),
        data_key_fd: Some(3),
        database_sealing: sealing,
        ..Config::default()
    }
}

async fn make_module(dir: &Path, id: &str, key: Option<&DataKey>) {
    let schema = serde_json::json!({
        "max_mb": 1,
        "tables": [{ "name": "points", "columns": [{ "name": "points", "type": "int" }] }]
    });
    let keys = key.map(|key| ModuleKeys::new(std::sync::Arc::new(key.clone())));
    let files = SqliteData::new(dir.join("modules"), keys, tokio::runtime::Handle::current());
    let schema = validate_data_schema(&schema).unwrap();
    files.apply_schema(id, &schema).await.unwrap();
}

/// The header stays, so that it still looks like what it was.
fn damage(path: &Path) -> Vec<u8> {
    let mut bytes = std::fs::read(path).unwrap();
    bytes[100..].fill(0xA5);
    std::fs::write(path, &bytes).unwrap();
    bytes
}

/// A server's store on the settled files, as `run` makes it.
async fn served(config: &Config, key: &DataKey) -> anyhow::Result<Store> {
    let settled = db::open_settled(config).await?;
    let modules = Path::new(&config.database_path).with_file_name("modules");
    let store = Store::new(settled.pool)
        .with_encrypted_modules(settled.encrypted)
        .with_modules_off(settled.modules_off)
        .with_modules_dir(modules)
        .with_data_key(key.clone())
        .with_key_origin(KeyOrigin::of(config, KeySource::Environment, None));
    store.admit_data_key(false).await?;
    Ok(store)
}

async fn problem(store: &Store, subject: &str) -> Option<String> {
    let all = store.data_key_problems().await.unwrap();
    all.into_iter()
        .find(|(open, _)| *open == subject)
        .map(|(_, text)| text)
}

#[tokio::test(flavor = "multi_thread")]
async fn a_damaged_module_file_turns_off_that_module_only() {
    let (dir, _guard) = TestDirGuard::new("slimm-unreadable-module");
    let key = DataKey::ephemeral();
    let plain = config(&dir, &key, false);
    db::open(&plain).await.unwrap().close().await;
    make_module(&dir, "scores", None).await;
    make_module(&dir, "broken", None).await;
    let file = dir.join("modules/broken.db");
    let bytes = damage(&file);

    let on = config(&dir, &key, true);
    let store = served(&on, &key).await.unwrap();
    assert!(std::fs::read(&file).unwrap() == bytes, "the damaged file");
    let good = dir.join("modules/scores.db");
    assert_eq!(state_of(&good).unwrap(), FileState::Sealed);
    let told = problem(&store, "module_data_unreadable").await.unwrap();
    assert!(
        told.contains("broken") && !told.contains("scores"),
        "{told}"
    );

    let into = dir.join("snapshot");
    db::snapshot::take(&on, &key, true, &into).unwrap();
    assert!(into.join("scores.db.sha256").exists());
    assert!(into.join("broken.db.error").exists() && !into.join("broken.db").exists());

    std::fs::remove_file(&file).unwrap();
    assert_eq!(problem(&store, "module_data_unreadable").await, None);
}

#[tokio::test(flavor = "multi_thread")]
async fn what_the_old_key_cannot_open_is_named_and_left_only_when_told_to() {
    for sealed in [false, true] {
        let (dir, _guard) = TestDirGuard::new("slimm-unreadable-values");
        let (lost, old, new) = (
            DataKey::ephemeral(),
            DataKey::ephemeral(),
            DataKey::ephemeral(),
        );
        let before = config(&dir, &old, sealed);
        let pool = db::open_settled(&before).await.unwrap().pool;
        let mut conn = pool.acquire().await.unwrap();
        sqlx::query("PRAGMA foreign_keys = OFF")
            .execute(&mut *conn)
            .await
            .unwrap();
        for (key, value) in [("good", &old), ("bad", &lost)] {
            let context = format!("module-setting:scores:{key}");
            let value = value.seal_prefixed("msec1:", &context, "word");
            sqlx::query("INSERT INTO module_settings VALUES (?, ?, ?, 1)")
                .bind("scores")
                .bind(key)
                .bind(value.unwrap())
                .execute(&mut *conn)
                .await
                .unwrap();
        }
        drop(conn);
        pool.close().await;
        make_module(&dir, "scores", sealed.then_some(&old)).await;
        make_module(&dir, "broken", sealed.then_some(&old)).await;
        let file = dir.join("modules/broken.db");
        let bytes = damage(&file);

        let refused = key_change::change(&before, &old, &new, false).await;
        let told = format!("{:#}", refused.unwrap_err());
        assert!(told.contains("--leave-unreadable"), "{told}");
        let named = if sealed { "broken" } else { "scores: bad" };
        assert!(told.contains(named), "{told}");
        let as_before = served(&before, &old).await.err().unwrap().to_string();
        assert!(as_before.contains("module secrets"), "{as_before}");

        let left = key_change::change(&before, &old, &new, true).await.unwrap();
        let mut named = vec!["the module secret scores: bad"];
        if sealed {
            named.insert(0, "the data of the module broken");
        }
        assert_eq!(left.unreadable, named);
        assert!(std::fs::read(&file).unwrap() == bytes, "the damaged file");
        // Said again without the flag: it is done, and the value no key opens says nothing.
        let again = key_change::change(&before, &old, &new, false)
            .await
            .unwrap();
        assert_eq!(again, key_change::Left::default());

        let store = served(&config(&dir, &new, sealed), &new).await.unwrap();
        let told = problem(&store, "module_secrets_unreadable").await.unwrap();
        assert!(told.contains("bad") && !told.contains("good"), "{told}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn plain_copies_beside_an_encrypted_database_are_told() {
    let (dir, _guard) = TestDirGuard::new("slimm-unreadable-copies");
    let key = DataKey::ephemeral();
    let plain = config(&dir, &key, false);
    db::open(&plain).await.unwrap().close().await;
    make_module(&dir, "scores", None).await;
    let copies = [
        dir.join("slimm.db.before"),
        dir.join("modules/scores.db.old"),
    ];
    std::fs::copy(dir.join("slimm.db"), &copies[0]).unwrap();
    std::fs::copy(dir.join("modules/scores.db"), &copies[1]).unwrap();
    std::fs::write(dir.join("notes.txt"), "no database").unwrap();

    let on = config(&dir, &key, true);
    let store = served(&on, &key).await.unwrap();
    let told = problem(&store, "plain_copies").await.unwrap();
    assert!(
        copies
            .iter()
            .all(|copy| told.contains(copy.to_str().unwrap())),
        "{told}"
    );
    assert!(
        !told.contains("notes.txt") && !told.contains("slimm.db,"),
        "{told}"
    );
    for copy in &copies {
        std::fs::remove_file(copy).unwrap();
    }
    assert_eq!(problem(&store, "plain_copies").await, None);
    assert!(sealing::settle(&on).await.unwrap().is_empty());
}
