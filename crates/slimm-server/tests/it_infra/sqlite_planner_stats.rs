// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The pool runs `PRAGMA optimize` as a connection closes, and a sweep does it for the store, whose
//! writing connection stays open. So the planner works from statistics instead of guessing on
//! every join. Nothing else in the server ever runs `ANALYZE`.

use crate::support;
use slimm_server::config::Config;

async fn open(path: &str) -> sqlx::SqlitePool {
    let config = Config {
        port: 0,
        database_path: path.to_owned(),
        hash_concurrency: 2,
        ..Config::default()
    };
    slimm_server::db::connect(&config)
        .await
        .expect("connect + migrate")
}

async fn stat_tables(pool: &sqlx::SqlitePool) -> i64 {
    sqlx::query_scalar("SELECT COUNT(*) FROM sqlite_master WHERE name = 'sqlite_stat1'")
        .fetch_one(pool)
        .await
        .unwrap()
}

#[tokio::test]
async fn closing_the_pool_leaves_planner_statistics_behind() {
    // Unseeded, because the shared template database is itself closed through this pool.
    let (path, _guard) = support::TestDbGuard::empty("slimm-planner-stats");
    let pool = open(&path).await;
    assert_eq!(
        stat_tables(&pool).await,
        0,
        "a new database starts with statistics"
    );
    sqlx::query("SELECT id FROM messages WHERE channel_id = x'00' AND deleted_at IS NULL ORDER BY seq DESC LIMIT 10")
        .fetch_all(&pool)
        .await
        .unwrap();
    pool.close().await;

    let reopened = open(&path).await;
    assert_eq!(
        stat_tables(&reopened).await,
        1,
        "no connection analyzed anything while closing"
    );
    let rows: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM sqlite_stat1")
        .fetch_one(&reopened)
        .await
        .unwrap();
    assert!(rows > 0, "sqlite_stat1 exists but holds no statistics");
}

#[tokio::test]
async fn the_sweep_leaves_statistics_for_tables_that_its_connection_never_read() {
    let (path, _guard) = support::TestDbGuard::empty("slimm-planner-sweep");
    let pool = open(&path).await;
    sqlx::query(
        "INSERT INTO users (id, username, display_name, created_at) VALUES (x'01', 'a', 'A', 1)",
    )
    .execute(&pool)
    .await
    .unwrap();
    let store = slimm_server::store::Store::new(pool.clone());
    store.refresh_query_statistics().await.unwrap();
    let about: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM sqlite_stat1 WHERE tbl = 'users'")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert!(about > 0, "nothing was analysed");
}

#[tokio::test]
async fn a_copy_leaves_statistics_for_the_tables_it_filled() {
    let (path, _guard) = support::TestDbGuard::empty("slimm-planner-copy");
    let pool = open(&path).await;
    let store = slimm_server::store::Store::new(pool.clone());
    store.create_channel("general", "text").await.unwrap();
    store.refresh_statistics_after_a_copy().await.unwrap();
    let about: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM sqlite_stat1 WHERE tbl = 'channels'")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert!(about > 0, "nothing was analysed");
}
