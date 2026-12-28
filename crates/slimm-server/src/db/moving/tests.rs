// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

use std::time::Duration;

use super::*;

/// The database of a Space before the last migration, with `sql` run in it.
async fn older(name: &str, sql: &'static str) -> PathBuf {
    let path = std::env::temp_dir().join(format!("slimm-{name}-{}.db", std::process::id()));
    let _ = std::fs::remove_file(&path);
    let mut versions: Vec<i64> = crate::db::MIGRATIONS.iter().map(|it| it.version).collect();
    versions.sort_unstable();
    let options = beside(&path).create_if_missing(true);
    let pool = small_pool(options, None).await.unwrap();
    pool.execute("PRAGMA synchronous = OFF; PRAGMA journal_mode = MEMORY")
        .await
        .unwrap();
    let before = versions[versions.len() - 2];
    crate::db::MIGRATIONS.run_to(before, &pool).await.unwrap();
    pool.execute(sql).await.unwrap();
    pool.close().await;
    path
}

async fn schema(path: &Path, kind: &str) -> Vec<String> {
    let pool = small_pool(beside(path), None).await.unwrap();
    let found = sqlx::query_scalar("SELECT name FROM sqlite_schema WHERE type = ? ORDER BY name");
    let found = found.bind(kind).fetch_all(&pool).await.unwrap();
    pool.close().await;
    found
}

#[tokio::test]
async fn nothing_that_came_runs_while_a_database_is_brought_up_to_date() {
    let plain = older("plain", "SELECT 1").await;
    // Each migration writes a row there, so this one would never end.
    let odd = older(
        "endless",
        "CREATE VIEW odd AS WITH RECURSIVE n (x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM n) SELECT x FROM n;
         CREATE TRIGGER odd_trigger AFTER INSERT ON _sqlx_migrations BEGIN SELECT count(*) FROM odd; END",
    )
    .await;
    for path in [&plain, &odd] {
        let admitted = tokio::time::timeout(Duration::from_secs(60), admit(path, None));
        admitted.await.expect("it ends").unwrap();
    }
    assert!(schema(&odd, "view").await.iter().all(|name| name != "odd"));
    let triggers = schema(&odd, "trigger").await;
    assert!(!triggers.is_empty());
    assert_eq!(triggers, schema(&plain, "trigger").await);
    for path in [plain, odd] {
        std::fs::remove_file(path).unwrap();
    }
}

/// What was moved is deleted at its source right after the commit made here.
#[test]
fn a_commit_that_takes_over_waits_for_the_disk() {
    let name = format!("slimm-serving-{}.db", std::process::id());
    let path = std::env::temp_dir().join(name);
    let link = Link::serving(&path, None).unwrap();
    assert_eq!(link.count("PRAGMA synchronous").unwrap(), 2);
    drop(link);
    std::fs::remove_file(path).unwrap();
}
