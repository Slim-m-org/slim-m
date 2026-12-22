// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The web app message sweep runs every 30 seconds on every server, so it must start from the
//! small tables and seek replies by index, never scan `messages` once per message.

use slimm_server::store::REMOVABLE_WEB_APP_MESSAGES_SQL;
use sqlx::{AssertSqlSafe, Row};

use crate::support;

#[tokio::test]
async fn the_sweep_never_scans_messages_and_seeks_replies_by_index() {
    let (path, _guard) = support::TestDbGuard::new("slimm-web-app-sweep-plan");
    let config = slimm_server::config::Config {
        port: 0,
        database_path: path,
        hash_concurrency: 2,
        ..slimm_server::config::Config::default()
    };
    let pool = slimm_server::db::connect(&config)
        .await
        .expect("connect + migrate");

    let explain = format!("EXPLAIN QUERY PLAN {REMOVABLE_WEB_APP_MESSAGES_SQL}");
    let plan: Vec<String> = sqlx::query(AssertSqlSafe(explain))
        .fetch_all(&pool)
        .await
        .expect("plan")
        .iter()
        .map(|row| row.get::<String, _>("detail"))
        .collect();

    let scans_messages = plan
        .iter()
        .any(|step| step.starts_with("SCAN m") || step.starts_with("SCAN r"));
    assert!(!scans_messages, "the sweep scans messages: {plan:?}");
    assert!(
        plan.iter().any(|step| step.contains("messages_reply_to")),
        "the reply check must seek messages_reply_to: {plan:?}"
    );
}
