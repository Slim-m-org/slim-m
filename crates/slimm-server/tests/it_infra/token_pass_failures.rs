// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The hourly pass that deletes several things with a promised date, while one of them fails.

use slimm_server::run_token_sweep_pass;

use crate::support::app::TestApp;

/// Runs one pass while `table` cannot be read; whether the pass counts as a good one.
async fn counts_as_good_without(prefix: &str, table: Option<&str>) -> bool {
    let app = TestApp::start(prefix).await;
    if let Some(table) = table {
        let sql = format!("ALTER TABLE {table} RENAME TO {table}_away");
        sqlx::query(sqlx::AssertSqlSafe(sql))
            .execute(&app.pool)
            .await
            .unwrap();
    }
    run_token_sweep_pass(&app.store).await;
    let runs = app.store.sweep_statuses().await.unwrap();
    runs.iter().any(|run| run.name == "token")
}

#[tokio::test]
async fn a_pass_in_which_all_went_well_is_recorded() {
    assert!(counts_as_good_without("token-pass-well", None).await);
}

#[tokio::test]
async fn a_pass_that_could_not_delete_tokens_is_not_recorded() {
    assert!(!counts_as_good_without("token-pass-tokens", Some("ws_tickets")).await);
}

#[tokio::test]
async fn a_pass_that_could_not_delete_debug_logs_is_not_recorded() {
    assert!(!counts_as_good_without("token-pass-logs", Some("debug_logs")).await);
}

#[tokio::test]
async fn a_pass_that_could_not_delete_call_times_is_not_recorded() {
    let app = TestApp::start("call-pass-failure").await;
    for table in ["voice_sessions", "voice_call_events"] {
        let sql = format!("ALTER TABLE {table} RENAME TO {table}_away");
        sqlx::query(sqlx::AssertSqlSafe(sql))
            .execute(&app.pool)
            .await
            .unwrap();
    }
    slimm_server::run_voice_session_sweep_pass(&app.store).await;
    slimm_server::run_call_history_sweep_pass(&app.store).await;
    assert!(app.store.sweep_statuses().await.unwrap().is_empty());
}
