// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a running server does to database files it has open (decision 0157).
//!
//! Closing any descriptor of a file drops every POSIX lock the process holds on it, SQLite's own
//! included, and another SQLite program then takes the write-ahead log away under the server.
#![cfg(target_os = "linux")]

use std::path::Path;
use std::sync::Arc;

use slimm_server::config::Config;
use slimm_server::data_key::DataKey;
use slimm_server::db::{self, sealing};
use slimm_server::module_runtime::{
    DataBackend, DataSchema, ModuleKeys, SqliteData, validate_data_schema,
};
use slimm_server::store::Store;

use crate::support::TestDirGuard;
use crate::support::locks::is_locked_by;

fn is_locked(path: &Path) -> bool {
    is_locked_by(std::process::id(), path)
}

fn schema() -> DataSchema {
    validate_data_schema(&serde_json::json!({
        "max_mb": 1,
        "tables": [{ "name": "points", "columns": [{ "name": "points", "type": "int" }] }]
    }))
    .unwrap()
}

fn config(dir: &Path, key: &DataKey, sealing: bool) -> Config {
    Config {
        database_path: dir.join("slimm.db").to_str().unwrap().to_owned(),
        data_key: Some(key.to_base64()),
        data_key_fd: Some(3),
        database_sealing: sealing,
        backup_status_dir: Some(dir.to_str().unwrap().to_owned()),
        ..Config::default()
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_running_server_never_drops_its_locks() {
    for sealed in [false, true] {
        let (dir, _guard) = TestDirGuard::new("slimm-sealed-locks");
        let key = DataKey::ephemeral();
        let config = config(&dir, &key, sealed);
        sealing::settle(&config).await.unwrap();
        let pool = db::open(&config).await.unwrap();
        let database = dir.join("slimm.db");
        assert!(is_locked(&database), "sealed {sealed}: after opening");

        let encrypted = db::cipher::is_encrypted(&pool).await.unwrap();
        let store = Store::new(pool.clone())
            .with_data_key(key.clone())
            .with_encrypted_modules(encrypted);
        db::snapshot::spawn(&config, key.clone(), encrypted);
        let keys = store.module_keys();
        assert_eq!(keys.is_some(), sealed);
        assert!(is_locked(&database), "sealed {sealed}: after starting");

        let files = SqliteData::new(dir.join("modules"), keys, tokio::runtime::Handle::current());
        let files = Arc::new(files);
        files.apply_schema("scores", &schema()).await.unwrap();
        let reader = Arc::clone(&files);
        let read = tokio::task::spawn_blocking(move || reader.schema("scores"));
        assert!(
            read.await.unwrap().is_ok(),
            "sealed {sealed}: a module reads its data"
        );
        files.check_schema("scores", &schema()).await.unwrap();
        let module = dir.join("modules/scores.db");
        assert!(is_locked(&module), "sealed {sealed}: the module's file");

        // What the backup and the alerts do, with a second name of each open file lying about.
        std::fs::hard_link(&database, dir.join("slimm.db.bak")).unwrap();
        std::fs::hard_link(&module, dir.join("modules/scores.bak")).unwrap();
        if sealed {
            for modules in [false, true] {
                db::snapshot::take(&config, &key, modules, &dir.join("snapshot")).unwrap();
            }
        }
        let store = store.with_modules_dir(dir.join("modules"));
        store.data_key_problems().await.unwrap();
        assert!(is_locked(&database), "sealed {sealed}: at the end");
        assert!(
            is_locked(&module),
            "sealed {sealed}: the module's at the end"
        );
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_module_reads_its_data_in_an_encrypted_space() {
    let (dir, _guard) = TestDirGuard::new("slimm-sealed-module-data");
    let keys = ModuleKeys::new(Arc::new(DataKey::ephemeral()));
    let files = SqliteData::new(dir.clone(), Some(keys), tokio::runtime::Handle::current());
    files.apply_schema("scores", &schema()).await.unwrap();
    let read = tokio::task::spawn_blocking(move || files.schema("scores"));
    assert_eq!(read.await.unwrap().unwrap(), schema());
}
