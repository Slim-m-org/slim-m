// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! When the monitor calls a recorded sweep failing.

use std::time::Duration;

use slimm_server::http;

use crate::admin_alerts::{
    StatusDir, admin_and_member, list, monitor_for, now_ms, open_kinds, seeded,
};
use crate::support;

#[tokio::test]
async fn a_sweep_that_stopped_recording_is_an_alert_once_it_has_had_its_turns() {
    let (store, _guard) = seeded("slimm-alerts-monitor-sweeps").await;
    let (admin, _) = admin_and_member(&store).await;
    let state = support::app::state(store.clone());
    let router = http::router(state.clone());
    let dir = StatusDir::new();
    let now = now_ms();
    let mut monitor = monitor_for(&state, &dir, 0).await;

    monitor.tick(now, Duration::from_secs(60)).await;
    assert!(
        open_kinds(&list(&router, &admin).await).is_empty(),
        "a young process blames nobody"
    );

    monitor.tick(now, Duration::from_secs(72 * 3600)).await;
    assert!(open_kinds(&list(&router, &admin).await).contains(&"sweep_failing:token".to_owned()));
    for sweep in ["module_purges", "exports"] {
        let kind = format!("sweep_failing:{sweep}");
        assert!(
            open_kinds(&list(&router, &admin).await).contains(&kind),
            "{kind}"
        );
    }

    store.record_sweep_run("token", 0).await.unwrap();
    monitor.tick(now, Duration::from_secs(72 * 3600)).await;
    assert!(!open_kinds(&list(&router, &admin).await).contains(&"sweep_failing:token".to_owned()));
}

#[tokio::test]
async fn a_server_that_was_off_blames_no_sweep_before_it_could_run() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-alerts-monitor-off").await;
    let (admin, _) = admin_and_member(&store).await;
    let state = support::app::state(store.clone());
    let router = http::router(state.clone());
    let dir = StatusDir::new();
    let now = now_ms();
    let sweeps = ["token", "attachments", "canvas_ops", "module_purges"];
    for sweep in sweeps {
        store.record_sweep_run(sweep, 0).await.unwrap();
    }
    sqlx::query("UPDATE sweep_status SET last_run_at = 1")
        .execute(&pool)
        .await
        .unwrap();
    let failing =
        |kinds: Vec<String>| sweeps.map(|sweep| kinds.contains(&format!("sweep_failing:{sweep}")));

    let mut started = monitor_for(&state, &dir, 0).await;
    started.tick(now, Duration::from_secs(5)).await;
    assert!(open_kinds(&list(&router, &admin).await).is_empty());
    started.tick(now, Duration::from_secs(600)).await;
    let alerts = list(&router, &admin).await;
    assert_eq!(failing(open_kinds(&alerts)), [true; 4]);
    // Only one pass was missed while it ran, so the words may not count more.
    assert!(!alerts.to_string().contains("several"), "{alerts}");

    // A restart does not close an alert it cannot judge yet, so nobody is pushed twice.
    let mut restarted = monitor_for(&state, &dir, 0).await;
    restarted.tick(now, Duration::from_secs(5)).await;
    assert_eq!(failing(open_kinds(&list(&router, &admin).await)), [true; 4]);
}
