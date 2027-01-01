// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A page of older disconnects, which keep a name and no id, asks once for each name.

use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use axum::Router;
use serde_json::Value;
use slimm_server::http;
use slimm_server::permissions::Permissions;
use tracing_subscriber::Registry;
use tracing_subscriber::layer::SubscriberExt;

use crate::support;
use support::app::{call_as, register_account};
use support::statements::CountQueries;

const LINES: usize = 20;

/// How many lines of the page name the lounge, and the statements it took.
async fn page(router: &Router, token: &str, count: &AtomicUsize) -> (usize, usize) {
    count.store(0, Ordering::Relaxed);
    let uri = "/reports/history?limit=50";
    let (status, history) = call_as(router, "GET", uri, token, None).await;
    assert!(status.is_success(), "{status} {history}");
    let lines = history.as_array().unwrap();
    let named = |line: &&Value| line["reason"] == "lounge";
    (
        lines.iter().filter(named).count(),
        count.load(Ordering::Relaxed),
    )
}

#[tokio::test]
async fn older_lines_of_one_channel_cost_no_more_than_one_line() {
    let count = Arc::new(AtomicUsize::new(0));
    tracing::subscriber::set_global_default(Registry::default().with(CountQueries(count.clone())))
        .unwrap();
    let (store, pool, _db) = support::new_store_with_pool("slimm-older-call-lines").await;
    let admin = register_account(&store, "admin").await;
    let member = register_account(&store, "member").await;
    let moderator = register_account(&store, "moderator").await;
    let role = store
        .create_role("readers", Permissions::MANAGE_MESSAGES, false)
        .await
        .unwrap();
    store.assign_role(moderator.id, role).await.unwrap();
    store.create_channel("lounge", "voice").await.unwrap();
    let router = http::router(support::app::state(store));

    let mut costs = Vec::new();
    for written in 1..=LINES {
        sqlx::query(
            "INSERT INTO moderation_audit_log (actor_id, subject_id, action, reason, created_at)
             VALUES (?, ?, 'voice_kick', 'lounge', ?)",
        )
        .bind(admin.id)
        .bind(member.id)
        .bind(written as i64)
        .execute(&pool)
        .await
        .unwrap();
        if [1, LINES].contains(&written) {
            // The first page also fills what later ones find in memory.
            page(&router, &moderator.token, &count).await;
            let (named, cost) = page(&router, &moderator.token, &count).await;
            assert_eq!(named, written);
            costs.push(cost);
        }
    }
    assert!(costs[0] > 0, "nothing was counted");
    assert_eq!(costs[0], costs[1], "the names are looked up line by line");
}
