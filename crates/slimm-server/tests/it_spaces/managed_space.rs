// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `SLIMM_SPACE_NAME` names a new Space only, and `/version` says when a machine is managed.

use std::time::Duration;

use crate::support;
use slimm_server::admin_alerts::{Monitor, MonitorSettings};
use slimm_server::http::Managed;
use support::app::call;

#[tokio::test]
async fn a_new_space_takes_the_given_name_once() {
    let (store, _guard) = support::new_store("slimm-space-name-new").await;
    assert!(store.name_new_space("Ada's table").await.unwrap());
    assert!(!store.name_new_space("Another").await.unwrap());
    assert_eq!(store.deployment_name().await.unwrap(), "Ada's table");
}

#[tokio::test]
async fn a_space_with_an_account_keeps_its_name() {
    let (store, _guard) = support::new_store("slimm-space-name-used").await;
    support::app::register_id(&store, "ada").await;
    assert!(!store.name_new_space("Elsewhere").await.unwrap());
    assert_eq!(store.deployment_name().await.unwrap(), "slim-m");
}

#[tokio::test]
async fn version_says_managed_only_when_it_is() {
    let (store, _guard) = support::new_store("slimm-version-managed").await;
    let router = support::app::router(store.clone());
    let (_, plain) = call(&router, "GET", "/version", None, None).await;
    assert_eq!(plain["managed"], false);
    let managed = support::app::router(store).layer(axum::Extension(Managed));
    let (_, version) = call(&managed, "GET", "/version", None, None).await;
    assert_eq!(version["managed"], true);
}

#[tokio::test]
async fn a_managed_machine_raises_no_alert_only_its_operator_can_act_on() {
    let (store, _guard) = support::new_store("slimm-alerts-monitor-managed").await;
    let state = support::app::state(store.clone());
    let mut monitor = Monitor::new(
        &state,
        MonitorSettings {
            data_dir: std::env::temp_dir(),
            backup_status_dir: None,
            min_disk_free_mb: u64::MAX,
            managed: true,
        },
    );

    monitor.tick(0, Duration::from_secs(60)).await;

    let open = store.open_admin_alert_subjects("disk_low").await.unwrap();
    assert!(open.is_empty(), "{open:?}");
}
