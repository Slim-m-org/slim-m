// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A permission write records whose override changed and which bits, on every route that writes one.

use axum::Router;
use serde_json::{Value, json};
use slimm_server::permissions::Permissions;
use tower::ServiceExt;

use crate::admin_audit_hardening::{Deployment, bare, deployment, json_request, log, member_with};
use crate::admin_audit_search::everyone_id;
use crate::support::app::{app, json_body};

const VIEW: i64 = 1 << 1;
const CONNECT: i64 = 1 << 11;

async fn send(router: &Router, method: &str, uri: &str, d: &Deployment, body: Option<Value>) {
    let request = match body {
        Some(body) => json_request(method, uri, &d.admin_token, &body),
        None => bare(method, uri, &d.admin_token),
    };
    let response = router.clone().oneshot(request).await.unwrap();
    assert!(
        response.status().is_success(),
        "{method} {uri}: {}",
        response.status()
    );
}

async fn newest(router: &Router, d: &Deployment, action: &str) -> Value {
    let rows = log(router, &d.admin_token).await;
    rows.iter()
        .find(|row| row["action"] == action)
        .unwrap_or_else(|| panic!("no {action} in {rows:?}"))["detail"]
        .clone()
}

#[tokio::test]
async fn setting_and_clearing_an_override_say_for_whom_and_what() {
    let d = deployment("slimm-audit-perm-set").await;
    let bot = d
        .store
        .create_user("jellyfin", "Jellyfin")
        .await
        .unwrap()
        .id;
    let router = app(d.store.clone());
    let uri = format!("/channels/{}/overwrites/member/{bot}", d.general);

    send(
        &router,
        "PUT",
        &uri,
        &d,
        Some(json!({ "deny": VIEW | CONNECT })),
    )
    .await;
    let set = newest(&router, &d, "channel.overwrite_set").await;
    assert_eq!(
        set["overwrites"],
        json!([{ "kind": "member", "id": bot.to_string(), "was": [0, 0], "now": [0, VIEW | CONNECT] }])
    );
    send(&router, "DELETE", &uri, &d, None).await;
    let cleared = newest(&router, &d, "channel.overwrite_clear").await;
    assert_eq!(
        cleared["overwrites"],
        json!([{ "kind": "member", "id": bot.to_string(), "was": [0, VIEW | CONNECT], "now": [0, 0] }])
    );
}

#[tokio::test]
async fn a_bulk_write_and_a_category_write_and_a_sync_record_each_changed_target() {
    let d = deployment("slimm-audit-perm-bulk").await;
    let everyone = everyone_id(&d.store).await;
    let member = d.store.create_user("kit", "Kit").await.unwrap().id;
    let category = d.store.create_category("Rooms").await.unwrap().id;
    let router = app(d.store.clone());

    let entries = json!({ "overwrites": [
        { "kind": "role", "id": everyone.to_string(), "allow": 0, "deny": CONNECT },
        { "kind": "member", "id": member.to_string(), "allow": VIEW, "deny": 0 },
    ] });
    let uri = format!("/channels/{}/overwrites", d.general);
    send(&router, "PUT", &uri, &d, Some(entries.clone())).await;
    let bulk = newest(&router, &d, "channel.overwrites").await;
    assert_eq!(bulk["overwrites"].as_array().unwrap().len(), 2, "{bulk}");

    let uri = format!("/categories/{category}/overwrites");
    send(&router, "PUT", &uri, &d, Some(entries)).await;
    let in_category = newest(&router, &d, "category.overwrites").await;
    assert_eq!(in_category["overwrites"].as_array().unwrap().len(), 2);
    assert_eq!(
        in_category["overwrites"][0]["now"],
        json!([0, CONNECT]),
        "{in_category}"
    );

    let response = router
        .clone()
        .oneshot(json_request(
            "POST",
            "/channels",
            &d.admin_token,
            &json!({ "name": "hall", "kind": "voice", "category_id": category.to_string() }),
        ))
        .await
        .unwrap();
    let moved = json_body(response).await["id"].as_str().unwrap().to_owned();
    send(
        &router,
        "PUT",
        &format!("/channels/{moved}/overwrites/role/{everyone}"),
        &d,
        Some(json!({ "deny": VIEW })),
    )
    .await;
    send(
        &router,
        "POST",
        &format!("/channels/{moved}/overwrites/sync"),
        &d,
        None,
    )
    .await;
    let synced = newest(&router, &d, "channel.overwrites_sync").await;
    let changed = synced["overwrites"].as_array().unwrap();
    let everyone_row = changed
        .iter()
        .find(|c| c["id"] == everyone.to_string())
        .unwrap();
    assert_eq!(everyone_row["was"], json!([0, VIEW]), "{synced}");
    assert_eq!(everyone_row["now"], json!([0, CONNECT]), "{synced}");
}

#[tokio::test]
async fn a_reader_who_cannot_view_the_channel_is_told_nothing_about_the_change() {
    let d = deployment("slimm-audit-perm-hidden").await;
    let (manager, manager_token) =
        member_with(&d.store, "manager", Permissions::MANAGE_SERVER).await;
    let router = app(d.store.clone());
    let uri = format!("/channels/{}/overwrites/member/{manager}", d.general);
    send(&router, "PUT", &uri, &d, Some(json!({ "deny": VIEW }))).await;

    let response = router
        .clone()
        .oneshot(bare("GET", "/space/audit-log", &manager_token))
        .await
        .unwrap();
    let rows = json_body(response).await;
    assert_eq!(rows[0]["detail"], json!({ "redacted": true }), "{rows}");
}
