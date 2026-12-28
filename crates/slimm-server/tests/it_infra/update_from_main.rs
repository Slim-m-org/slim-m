// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A server that has migrations with higher numbers than one that is new to it. The number was
//! taken by a branch that others overtook, and databases in use have all those after it already.

use slimm_server::config::Config;
use slimm_server::db;
use sqlx::SqlitePool;
use sqlx::migrate::Migrator;

use crate::support::{self, TestDbGuard, TestDirGuard};

const OVERTAKEN: i64 = 380;
const NEWEST_BEFORE: i64 = 425;

async fn schema(pool: &SqlitePool) -> Vec<(String, String)> {
    sqlx::query_as("SELECT name, sql FROM sqlite_schema WHERE sql IS NOT NULL ORDER BY name")
        .fetch_all(pool)
        .await
        .unwrap()
}

async fn applied(pool: &SqlitePool) -> Vec<i64> {
    sqlx::query_scalar("SELECT version FROM _sqlx_migrations WHERE success ORDER BY version")
        .fetch_all(pool)
        .await
        .unwrap()
}

#[tokio::test]
async fn a_lower_number_is_applied_to_a_database_that_has_the_higher_ones() {
    // Its own folder: the copies made before an update lie beside the database, for all of them.
    let (folder, _guard) = TestDirGuard::new("slimm-overtaken");
    std::fs::create_dir(&folder).unwrap();
    let path = folder.join("slimm.db").to_string_lossy().into_owned();
    let pool = support::migration_db::pool(support::migration_db::options(&path)).await;
    let mut before = Migrator::new(std::path::Path::new("./migrations"))
        .await
        .unwrap();
    before.migrations = before
        .iter()
        .filter(|one| one.version != OVERTAKEN && one.version <= NEWEST_BEFORE)
        .cloned()
        .collect();
    before.run(&pool).await.unwrap();
    let old = applied(&pool).await;
    assert_eq!(old.last(), Some(&NEWEST_BEFORE));
    assert!(!old.contains(&OVERTAKEN));
    sqlx::query("INSERT INTO users (id, username, display_name, created_at) VALUES (x'01', 'ada', 'Ada', 1)")
        .execute(&pool)
        .await
        .unwrap();
    pool.close().await;

    let config = Config {
        database_path: path.clone(),
        ..Config::default()
    };
    let pool = db::connect(&config).await.unwrap();
    assert!(applied(&pool).await.contains(&OVERTAKEN));
    let ada: String = sqlx::query_scalar("SELECT display_name FROM users WHERE username = 'ada'")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(ada, "Ada");
    let copies = db::pre_update::copies_beside(std::path::Path::new(&path));
    assert_eq!(copies.len(), 1, "the way back to the version before");

    let (new, _new_guard) = TestDbGuard::empty("slimm-overtaken-new");
    let config = Config {
        database_path: new,
        ..Config::default()
    };
    let fresh = db::connect(&config).await.unwrap();
    assert_eq!(schema(&pool).await, schema(&fresh).await);
    pool.close().await;

    // The version before refuses it, which is why the copy is there.
    let pool = support::migration_db::pool(support::migration_db::options(&path)).await;
    let refused = before.run(&pool).await.unwrap_err().to_string();
    assert!(refused.contains("380"), "{refused}");
}
