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

/// Ticks twice a minute apart and answers how many containers were created.
async fn created_over_two_ticks(w: &HostWorld) -> usize {
    let before = w.fake.calls("create").len();
    for _ in 0..2 {
        w.advance(60_000);
        w.tick().await;
    }
    w.fake.calls("create").len() - before
}

#[tokio::test]
async fn what_a_later_supervisor_adds_to_a_definition_replaces_nothing() {
    let w = host_world("slimm-hostrun-replace-unknown", true, true).await;
    w.running().await;
    w.fake.with(|f| {
        f.redefine = Some(|definition| {
            definition["a_later_default"] = json!(true);
            definition["limits"]["a_later_limit"] = json!(5);
            definition["env"]["A_LATER_VALUE"] = json!("x");
        });
    });

    assert_eq!(created_over_two_ticks(&w).await, 0);
}

#[tokio::test]
async fn a_container_that_differs_as_soon_as_it_is_made_waits_before_the_next() {
    let w = host_world("slimm-hostrun-replace-wait", true, true).await;
    w.running().await;
    w.fake
        .with(|f| f.redefine = Some(|definition| definition["egress"] = json!([])));
    let before = w.fake.calls("create").len();

    w.tick().await;
    assert_eq!(w.fake.calls("create").len(), before + 1);
    w.tick().await;
    assert_eq!(w.fake.calls("create").len(), before + 1, "it waits");
    assert!(w.status().await["last_error"].is_string());
    w.advance(1_100);
    w.tick().await;
    assert_eq!(w.fake.calls("create").len(), before + 2);
}
