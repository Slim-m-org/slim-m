// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What runs in the other process: the server's own pool and module files, opened as it opens them.

use std::path::{Path, PathBuf};

use serde_json::json;
use slimm_server::config::Config;
use slimm_server::module_runtime::validate_data_schema;

use crate::support::data_rig::{Rig, files, xp_schema};

/// Not a test of its own: `Space::inside` starts it with the settings it needs.
#[tokio::test(flavor = "multi_thread")]
async fn child() {
    let Some(data) = std::env::var_os("SECOND_PLACE_CHILD").map(PathBuf::from) else {
        return;
    };
    let config = Config::from_env().unwrap();
    let pool = slimm_server::db::open_for_serving(&config).await.unwrap();
    let synchronous: i64 = sqlx::query_scalar("PRAGMA synchronous")
        .fetch_one(&pool)
        .await
        .unwrap();
    println!("synchronous {synchronous}");
    writers(&pool).await;
    upkeep(&pool, &data).await;
    module_files(&data).await;
    pool.close().await;
}

/// SQLite lets nobody queue for its write lock, so on a busy computer one of eight can miss it for its whole 5 s.
async fn begins(pool: &sqlx::SqlitePool) -> sqlx::Transaction<'static, sqlx::Sqlite> {
    for _ in 0..5 {
        match pool.begin_with("BEGIN IMMEDIATE").await {
            Err(sqlx::Error::Database(err)) if err.code().as_deref() == Some("5") => {}
            begun => return begun.unwrap(),
        }
    }
    panic!("the write lock was never free");
}

/// All eight connections at once, some of them giving up.
async fn writers(pool: &sqlx::SqlitePool) {
    for statement in [
        "DROP TABLE IF EXISTS lab",
        "CREATE TABLE lab (id INTEGER PRIMARY KEY, body TEXT)",
    ] {
        sqlx::query(statement).execute(pool).await.unwrap();
    }
    let tasks = (0..80).map(|k| {
        let pool = pool.clone();
        tokio::spawn(async move {
            let mut tx = begins(&pool).await;
            sqlx::query("INSERT INTO lab (body) VALUES (?)")
                .bind(format!("{k} {}", "x".repeat(k * 20)))
                .execute(&mut *tx)
                .await
                .unwrap();
            if k % 4 == 0 {
                tx.rollback().await.unwrap();
            } else {
                tx.commit().await.unwrap();
            }
        })
    });
    for task in futures_util::future::join_all(tasks).await {
        task.unwrap();
    }
    let rows: i64 = sqlx::query_scalar("SELECT count(*) FROM lab WHERE body NOT LIKE '0 %'")
        .fetch_one(pool)
        .await
        .unwrap();
    assert_eq!(rows % 60, 0);
}

async fn upkeep(pool: &sqlx::SqlitePool, data: &Path) {
    let checkpoint = "PRAGMA wal_checkpoint(TRUNCATE)";
    for statement in [
        "DELETE FROM lab WHERE id % 3 = 0",
        "VACUUM",
        checkpoint,
        "INSERT INTO lab (body) VALUES ('after')",
        "PRAGMA optimize",
    ] {
        sqlx::query(statement).execute(pool).await.unwrap();
    }
    let snapshot = data.join("snapshot.db");
    let _ = std::fs::remove_file(&snapshot);
    sqlx::query("VACUUM INTO ?")
        .bind(snapshot.to_str())
        .execute(pool)
        .await
        .unwrap();
    assert!(snapshot.metadata().unwrap().len() > 0);
}

async fn module_files(data: &Path) {
    let dir = data.join("modules");
    let mut rig = Rig::new(&dir, "points", xp_schema()).await;
    for k in 0..20 {
        rig.ok(json!({ "op": "insert", "table": "xp", "values": { "user_id": format!("member {k} {}", uuid::Uuid::now_v7()) } }));
    }
    // Opened again and found up to date.
    let schema = validate_data_schema(&xp_schema()).unwrap();
    files(&dir).apply_schema("points", &schema).await.unwrap();
    // Deleted and installed again under the same name.
    drop(rig);
    let data = files(&dir);
    assert!(data.delete_data("points").await.unwrap());
    data.apply_schema("points", &schema).await.unwrap();
}
