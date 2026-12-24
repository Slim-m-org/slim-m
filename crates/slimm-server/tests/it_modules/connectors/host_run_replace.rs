// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! An update whose old container could not be removed: the monitor replaces it whatever changed.

use axum::http::StatusCode;
use serde_json::{Value, json};

use super::host_run_world::{HostWorld, host_world};

/// Updates while the runtime refuses the removal, then lets it through and runs the monitor.
async fn update_past_a_stuck_removal(
    name: &str,
    edit: impl FnOnce(&mut Value),
) -> (HostWorld, Value) {
    let w = host_world(name, true, true).await;
    let run_id = w.running().await;
    {
        let mut served = w.served.lock().unwrap();
        served["version"] = json!("0.2.0");
        edit(&mut served["connector"]["host_run"]);
    }
    let asked = w.served.lock().unwrap()["connector"]["host_run"]["egress"].clone();
    w.fake.with(|f| f.fail_remove = true);
    let creates = w.fake.calls("create").len();
    let (status, body) = w
        .install(json!({"egress": asked, "egress_private": true}))
        .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(
        w.fake.calls("create").len(),
        creates,
        "nothing was replaced yet"
    );

    w.fake.with(|f| f.fail_remove = false);
    w.advance(60_000);
    w.tick().await;

    assert_eq!(w.fake.calls("create").len(), creates + 1, "replaced once");
    assert_eq!(w.fake.state(&run_id).as_deref(), Some("running"));
    w.advance(60_000);
    w.tick().await;
    assert_eq!(
        w.fake.calls("create").len(),
        creates + 1,
        "and then left alone"
    );
    let (_, create) = w.fake.calls("create").last().cloned().unwrap();
    (w, create)
}

#[tokio::test]
async fn an_update_of_only_the_hosts_replaces_a_container_that_stayed() {
    let hosts = json!([{"host": "api.example.com", "port": 443}]);
    let (_w, create) = update_past_a_stuck_removal("slimm-hostrun-replace-hosts", |ask| {
        ask["egress"] = hosts.clone();
    })
    .await;
    assert_eq!(create["egress"], hosts);
}

#[tokio::test]
async fn an_update_of_only_a_limit_replaces_a_container_that_stayed() {
    let (_w, create) = update_past_a_stuck_removal("slimm-hostrun-replace-limit", |ask| {
        ask["limits"]["memory_mib"] = json!(96);
    })
    .await;
    assert_eq!(create["limits"]["memory_mib"], json!(96));
}
