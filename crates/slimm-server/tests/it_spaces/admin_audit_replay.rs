// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The audit log's replay check: a write repeating the latest one on a resource writes no row, and any
//! other write to that resource ends the replay.

use serde_json::{Value, json};
use slimm_server::permissions::Permissions;
use tower::ServiceExt;

use super::admin_audit_hardening::{
    Deployment, bare, deployment, json_request, log, member_with, new_role,
};
use crate::support::app::{app, call_as};

#[tokio::test]
async fn two_different_puts_to_one_target_write_two_rows() {
    let d = deployment("slimm-audit-different-puts").await;
    let router = app(d.store.clone());
    let role_id = new_role(&router, &d.admin_token).await;
    let channel = d.store.create_channel("gated", "text").await.unwrap().id;
    let uri = format!("/channels/{channel}/overwrites/role/{role_id}");

    for allow in [4, 2, 2] {
        let put = json_request(
            "PUT",
            &uri,
            &d.admin_token,
            &json!({ "allow": allow, "deny": 0 }),
        );
        let status = router.clone().oneshot(put).await.unwrap().status();
        assert!(status.is_success(), "{status}");
    }

    let entries = log(&router, &d.admin_token).await;
    let puts = entries
        .iter()
        .filter(|e| e["action"] == "channel.overwrite_set")
        .count();
    assert_eq!(puts, 2, "{entries:?}");
}

#[tokio::test]
async fn an_overwrite_toggled_back_to_an_earlier_value_still_writes_its_row() {
    let d = deployment("slimm-audit-toggle-puts").await;
    let router = app(d.store.clone());
    let role_id = new_role(&router, &d.admin_token).await;
    let channel = d.store.create_channel("gated", "text").await.unwrap().id;
    let uri = format!("/channels/{channel}/overwrites/role/{role_id}");

    for allow in [4, 2, 4] {
        let put = json_request(
            "PUT",
            &uri,
            &d.admin_token,
            &json!({ "allow": allow, "deny": 0 }),
        );
        let status = router.clone().oneshot(put).await.unwrap().status();
        assert!(status.is_success(), "{status}");
    }

    let entries = log(&router, &d.admin_token).await;
    let puts = entries
        .iter()
        .filter(|e| e["action"] == "channel.overwrite_set")
        .count();
    assert_eq!(puts, 3, "{entries:?}");
}

#[tokio::test]
async fn assign_unassign_assign_of_one_role_writes_three_rows() {
    let d = deployment("slimm-audit-assign-cycle").await;
    let router = app(d.store.clone());
    let role_id = new_role(&router, &d.admin_token).await;
    let (member, _) = member_with(&d.store, "target", Permissions::NONE).await;
    let uri = format!("/members/{member}/roles/{role_id}");

    for method in ["PUT", "DELETE", "PUT"] {
        let status = router
            .clone()
            .oneshot(bare(method, &uri, &d.admin_token))
            .await
            .unwrap()
            .status();
        assert!(status.is_success(), "{status}");
    }

    let entries = log(&router, &d.admin_token).await;
    let actions: Vec<_> = entries
        .iter()
        .map(|e| e["action"].as_str().unwrap())
        .filter(|a| a.starts_with("role.") && *a != "role.create")
        .collect();
    assert_eq!(actions.len(), 3, "{entries:?}");
}

#[tokio::test]
async fn an_overwrite_cleared_and_set_again_is_recorded_each_time() {
    let d = deployment("slimm-audit-overwrite-cycle").await;
    let router = app(d.store.clone());
    let role = new_role(&router, &d.admin_token).await;
    let uri = format!("/channels/{}/overwrites/role/{role}", d.general);
    let set = json!({ "allow": 4, "deny": 0 });

    for step in ["PUT", "DELETE", "PUT"] {
        let request = match step {
            "PUT" => json_request("PUT", &uri, &d.admin_token, &set),
            _ => bare(step, &uri, &d.admin_token),
        };
        let response = router.clone().oneshot(request).await.unwrap();
        assert!(
            response.status().is_success(),
            "{step}: {}",
            response.status()
        );
    }

    let entries = log(&router, &d.admin_token).await;
    let mut actions: Vec<&str> = entries
        .iter()
        .filter_map(|e| e["action"].as_str())
        .filter(|a| a.starts_with("channel.overwrite_"))
        .collect();
    actions.reverse();
    assert_eq!(
        actions,
        [
            "channel.overwrite_set",
            "channel.overwrite_clear",
            "channel.overwrite_set"
        ]
    );
}

#[tokio::test]
async fn a_change_set_back_after_a_second_admin_changed_it_is_recorded() {
    let d = deployment("slimm-audit-two-admins").await;
    let router = app(d.store.clone());
    let (_, other_token) = member_with(&d.store, "other", Permissions::ADMINISTRATOR).await;
    let uri = format!("/channels/{}/retention", d.general);

    for (token, days) in [(&d.admin_token, 7), (&other_token, 30), (&d.admin_token, 7)] {
        let put = json_request("PUT", &uri, token, &json!({ "retention_days": days }));
        let status = router.clone().oneshot(put).await.unwrap().status();
        assert!(status.is_success(), "{status}");
    }

    let entries = log(&router, &d.admin_token).await;
    let changes = entries
        .iter()
        .filter(|e| e["action"] == "channel.retention")
        .count();
    assert_eq!(changes, 3, "{entries:?}");
}

/// How many rows with `action` the log holds after `steps`, each a method, a path and a body.
async fn rows_after(
    d: &Deployment,
    router: &axum::Router,
    action: &str,
    steps: &[(&str, &str, &Value)],
) -> usize {
    for (method, uri, body) in steps {
        let request = json_request(method, uri, &d.admin_token, body);
        let status = router.clone().oneshot(request).await.unwrap().status();
        assert!(status.is_success(), "{method} {uri}: {status}");
    }
    let entries = log(router, &d.admin_token).await;
    entries.iter().filter(|e| e["action"] == action).count()
}

#[tokio::test]
async fn an_overwrite_set_again_after_a_bulk_write_changed_it_is_recorded() {
    let d = deployment("slimm-audit-overwrite-bulk").await;
    let router = app(d.store.clone());
    let role = new_role(&router, &d.admin_token).await;
    let bulk = format!("/channels/{}/overwrites", d.general);
    let single = format!("{bulk}/role/{role}");
    let allow = json!({ "allow": 4, "deny": 0 });
    let deny = json!({ "overwrites": [{ "kind": "role", "id": role, "allow": 0, "deny": 4 }] });

    let steps = [
        ("PUT", single.as_str(), &allow),
        ("PUT", bulk.as_str(), &deny),
        ("PUT", single.as_str(), &allow),
        ("PUT", single.as_str(), &allow),
    ];
    let rows = rows_after(&d, &router, "channel.overwrite_set", &steps).await;
    assert_eq!(rows, 2, "the last write alone repeats the one before it");
}

/// Creates something over the API and returns its id.
async fn created(d: &Deployment, router: &axum::Router, uri: &str, body: Value) -> String {
    let (status, body) = call_as(router, "POST", uri, &d.admin_token, Some(body)).await;
    assert!(status.is_success(), "{uri}: {status} {body}");
    body["id"].as_str().unwrap().to_owned()
}

#[tokio::test]
async fn an_overwrite_set_again_after_a_sync_dropped_it_is_recorded() {
    let d = deployment("slimm-audit-overwrite-sync").await;
    let router = app(d.store.clone());
    let role = new_role(&router, &d.admin_token).await;
    let top = created(&d, &router, "/categories", json!({ "name": "top" })).await;
    let filed = json!({ "name": "filed", "kind": "text", "category_id": top });
    let channel = created(&d, &router, "/channels", filed).await;
    let nested = json!({ "name": "nested", "parent_id": top });
    let sub = created(&d, &router, "/categories", nested).await;
    let allow = json!({ "overwrites": [{ "kind": "role", "id": role, "allow": 4, "deny": 0 }] });

    for (bulk, action) in [
        (
            format!("/channels/{channel}/overwrites"),
            "channel.overwrites",
        ),
        (
            format!("/categories/{sub}/overwrites"),
            "category.overwrites",
        ),
    ] {
        let sync = format!("{bulk}/sync");
        let steps = [
            ("PUT", bulk.as_str(), &allow),
            ("POST", sync.as_str(), &Value::Null),
            ("PUT", bulk.as_str(), &allow),
        ];
        let rows = rows_after(&d, &router, action, &steps).await;
        assert_eq!(rows, 2, "{action}");
    }
}
