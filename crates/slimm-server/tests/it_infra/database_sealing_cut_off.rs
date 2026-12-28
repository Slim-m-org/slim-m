// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a rewrite of the database files that was cut off, or met another one, leaves (decision 0157).

use std::path::{Path, PathBuf};

use slimm_server::config::Config;
use slimm_server::data_key::DataKey;
use slimm_server::db::{self, key_change, sealing};
use slimm_server::module_runtime::{DataBackend, ModuleKeys, SqliteData, validate_data_schema};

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

fn modules(dir: &Path, key: Option<&DataKey>) -> SqliteData {
    let keys = key.map(|key| ModuleKeys::new(std::sync::Arc::new(key.clone())));
    SqliteData::new(dir.join("modules"), keys, tokio::runtime::Handle::current())
}

/// Gives the module's data a schema of `columns` columns, so that two states of it can be told apart.
async fn write(dir: &Path, key: Option<&DataKey>, columns: usize) {
    let columns: Vec<_> = (0..columns)
        .map(|n| serde_json::json!({ "name": format!("c{n}"), "type": "int" }))
        .collect();
    let schema = serde_json::json!({
        "max_mb": 1, "tables": [{ "name": "points", "columns": columns }]
    });
    let schema = validate_data_schema(&schema).unwrap();
    let files = modules(dir, key);
    files.apply_schema("scores", &schema).await.unwrap();
}

async fn columns(dir: &Path, key: Option<&DataKey>) -> usize {
    let files = modules(dir, key);
    let schema = tokio::task::spawn_blocking(move || files.schema("scores"));
    let schema = schema.await.unwrap();
    let schema = serde_json::to_value(schema.expect("the module's data is there")).unwrap();
    schema["tables"][0]["columns"].as_array().unwrap().len()
}

/// A stopped encrypted Space with a module's data in it, and where a changed copy of that waits.
async fn encrypted_space(dir: &Path, key: &DataKey) -> PathBuf {
    let config = config(dir, key, true);
    sealing::settle(&config).await.unwrap();
    db::open(&config).await.unwrap().close().await;
    write(dir, Some(key), 1).await;
    dir.join("modules/scores.db.newkey")
}

#[tokio::test(flavor = "multi_thread")]
async fn an_empty_copy_of_a_cut_off_key_change_replaces_nothing() {
    let (dir, _guard) = TestDirGuard::new("slimm-cut-off-empty");
    let key = DataKey::ephemeral();
    let waiting = encrypted_space(&dir, &key).await;
    let journal = dir.join("modules/scores.db.newkey-journal");
    std::fs::write(&waiting, "").unwrap();
    std::fs::write(&journal, "").unwrap();
    sealing::settle(&config(&dir, &key, true)).await.unwrap();
    assert_eq!(columns(&dir, Some(&key)).await, 1);
    assert!(!waiting.exists() && !journal.exists());
}

/// The change was killed before the main file, and the operator already gave the server the new key.
#[tokio::test(flavor = "multi_thread")]
async fn a_start_with_the_key_of_a_change_that_never_happened_changes_nothing() {
    let (dir, _guard) = TestDirGuard::new("slimm-cut-off-early");
    let (old, new) = (DataKey::ephemeral(), DataKey::ephemeral());
    let waiting = encrypted_space(&dir, &old).await;
    let (main, module) = (dir.join("slimm.db"), dir.join("modules/scores.db"));
    let before = [&main, &module].map(|path| std::fs::read(path).unwrap());
    let on = config(&dir, &old, true);
    key_change::change(&on, &old, &new, false).await.unwrap();
    std::fs::rename(&module, &waiting).unwrap();
    std::fs::write(&main, &before[0]).unwrap();
    std::fs::write(&module, &before[1]).unwrap();

    let refused = sealing::settle(&config(&dir, &new, true)).await;
    assert!(format!("{:#}", refused.unwrap_err()).contains("key"));
    assert!(std::fs::read(&module).unwrap() == before[1] && waiting.exists());
    sealing::settle(&on).await.unwrap();
    db::open(&on).await.unwrap().close().await;
    assert_eq!(columns(&dir, Some(&old)).await, 1);
    assert!(!waiting.exists());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_copy_left_from_long_ago_never_replaces_newer_data() {
    let (dir, _guard) = TestDirGuard::new("slimm-cut-off-old");
    let (old, new) = (DataKey::ephemeral(), DataKey::ephemeral());
    let waiting = encrypted_space(&dir, &old).await;
    let before = std::fs::read(dir.join("modules/scores.db")).unwrap();
    key_change::change(&config(&dir, &old, true), &old, &new, false)
        .await
        .unwrap();
    let copy = std::fs::read(dir.join("modules/scores.db")).unwrap();

    // As if that change had been killed before its end, then given up and the encryption with it.
    let (dir, _guard) = TestDirGuard::new("slimm-cut-off-old-plain");
    let plain = config(&dir, &old, false);
    db::open(&plain).await.unwrap().close().await;
    write(&dir, None, 2).await;
    let waiting = dir.join("modules").join(waiting.file_name().unwrap());
    std::fs::write(&waiting, &copy).unwrap();
    sealing::settle(&config(&dir, &new, true)).await.unwrap();
    assert_eq!(columns(&dir, Some(&new)).await, 2);
    assert!(!waiting.exists());

    // One that the key does not open is left where it is.
    std::fs::write(dir.join("modules/scores.db"), before).unwrap();
    std::fs::write(&waiting, "").unwrap();
    sealing::settle(&config(&dir, &new, true)).await.unwrap();
    assert!(waiting.exists());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_start_waits_for_a_rewrite_that_is_under_way() {
    let (dir, _guard) = TestDirGuard::new("slimm-cut-off-turn");
    let key = DataKey::ephemeral();
    let on = config(&dir, &key, true);
    db::open(&config(&dir, &key, false))
        .await
        .unwrap()
        .close()
        .await;
    let under_way = std::fs::File::open(&dir).unwrap();
    under_way.lock().unwrap();
    let copy = dir.join("slimm.db.rewriting");
    std::fs::write(&copy, "half").unwrap();
    let start = tokio::spawn(async move { sealing::settle(&on).await });
    tokio::time::sleep(std::time::Duration::from_millis(300)).await;
    assert_eq!(std::fs::read(&copy).unwrap(), b"half");
    drop(under_way);
    start.await.unwrap().unwrap();
    assert!(!copy.exists());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_plain_database_whose_key_was_changed_can_be_told_to_change_it_again() {
    let (dir, _guard) = TestDirGuard::new("slimm-cut-off-plain-change");
    let (old, new) = (DataKey::ephemeral(), DataKey::ephemeral());
    let config = config(&dir, &old, false);
    let pool = db::open(&config).await.unwrap();
    slimm_server::identity::load_or_create(&pool).await.unwrap();
    slimm_server::identity::seed::seal(&pool, &old)
        .await
        .unwrap();
    let seed = slimm_server::identity::seed::read_seed(&pool, &old).await;
    pool.close().await;
    for _ in 0..2 {
        key_change::change(&config, &old, &new, false)
            .await
            .unwrap();
    }
    let pool = db::open(&config).await.unwrap();
    let moved = slimm_server::identity::seed::read_seed(&pool, &new).await;
    assert_eq!(moved.unwrap(), seed.unwrap());
}

#[tokio::test(flavor = "multi_thread")]
async fn an_exported_plain_copy_is_its_owners_alone() {
    use std::os::unix::fs::PermissionsExt;
    let (dir, _guard) = TestDirGuard::new("slimm-export-private");
    let key = DataKey::ephemeral();
    encrypted_space(&dir, &key).await;
    let copy = dir.join("export.db");
    let on = config(&dir, &key, true);
    std::fs::set_permissions(dir.join("slimm.db"), PermissionsExt::from_mode(0o644)).unwrap();
    sealing::export_plain(&on, copy.clone()).await.unwrap();
    let mode = std::fs::metadata(&copy).unwrap().permissions().mode();
    assert_eq!(mode & 0o777, 0o600);
    assert!(sealing::export_plain(&on, copy).await.is_err());
}

/// As when the database is missing here and comes back from its second place.
#[tokio::test]
async fn a_plain_database_is_not_served_where_an_encrypted_one_was_asked_for() {
    let (dir, _guard) = TestDirGuard::new("slimm-cut-off-came-back");
    let key = DataKey::ephemeral();
    let off = config(&dir, &key, false);
    db::open(&off).await.unwrap().close().await;
    let refused = db::open_for_serving(&config(&dir, &key, true)).await;
    assert!(format!("{:#}", refused.unwrap_err()).contains("is not encrypted"));
    db::open_for_serving(&off).await.unwrap();
}
