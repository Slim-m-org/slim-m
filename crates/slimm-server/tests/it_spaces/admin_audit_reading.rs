// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a row of `/space/audit-log` tells each reader: category rows, override details, role
//! names, full pages over hidden matches, before and after of racing writes, and the search cap.

use axum::Router;
use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::ids::ChannelId;
use slimm_server::permissions::Permissions;
use slimm_server::store::OverwriteBatchEntry;
use tower::ServiceExt;

use crate::admin_audit_hardening::{Deployment, bare, deployment, json_request, member_with};
use crate::admin_audit_search::{everyone_id, get, seed};
use crate::support::app::{app, json_body};

const VIEW: i64 = 1 << 1;
const CONNECT: i64 = 1 << 11;

async fn write(router: &Router, d: &Deployment, method: &str, uri: &str, body: Option<Value>) {
    let request = match body {
        Some(body) => json_request(method, uri, &d.admin_token, &body),
        None => bare(method, uri, &d.admin_token),
    };
    let response = router.clone().oneshot(request).await.unwrap();
    assert!(response.status().is_success(), "{method} {uri}");
}

async fn created(router: &Router, d: &Deployment, uri: &str, body: &Value) -> String {
    let request = json_request("POST", uri, &d.admin_token, body);
    let response = router.clone().oneshot(request).await.unwrap();
    json_body(response).await["id"].as_str().unwrap().to_owned()
}

#[tokio::test]
async fn a_visible_channel_does_not_open_its_categorys_overrides() {
    let d = deployment("slimm-audit-category-sight").await;
    let bits = Permissions::MANAGE_SERVER.union(Permissions::MANAGE_ROLES);
    let (reader, token) = member_with(&d.store, "reader", bits).await;
    let kit = d.store.create_user("kit", "Kit").await.unwrap().id;
    let everyone = everyone_id(&d.store).await;
    let category = d.store.create_category("Quiet wing").await.unwrap().id;
    let deny = OverwriteBatchEntry {
        target_type: "role",
        target_id: everyone.0,
        allow: Permissions::NONE,
        deny: Permissions::VIEW_CHANNEL,
    };
    d.store
        .set_category_overwrites(d.store.turn().await.unwrap(), category, &[deny])
        .await
        .unwrap();
    let router = app(d.store.clone());
    let body = json!({ "name": "inside", "kind": "text", "category_id": category.to_string() });
    let inside = created(&router, &d, "/channels", &body).await;
    let inside = ChannelId(inside.parse().unwrap());
    d.store
        .set_member_overwrite(inside, reader, Permissions::VIEW_CHANNEL, Permissions::NONE)
        .await
        .unwrap();
    let id = category.to_string();
    let detail = json!({ "name": "Quiet wing", "overwrites": [
        { "kind": "member", "id": kit.to_string(), "was": [0, 0], "now": [0, 2] },
    ] });
    seed(&d, d.admin, "category.overwrites", Some(&id), detail).await;

    let rows = get(&router, &token, "action=category.overwrites").await;
    assert_eq!(rows[0]["detail"], json!({ "redacted": true }));
    for query in [
        format!("target={kit}"),
        format!("target={id}"),
        "q=Kit".into(),
        "q=quiet".into(),
    ] {
        assert!(get(&router, &token, &query).await.is_empty(), "{query}");
    }
}

#[tokio::test]
async fn override_details_are_for_readers_who_could_read_the_overrides() {
    let d = deployment("slimm-audit-override-readers").await;
    let (_, server_only) = member_with(&d.store, "server", Permissions::MANAGE_SERVER).await;
    let bits = Permissions::MANAGE_SERVER.union(Permissions::MANAGE_ROLES);
    let (_, both) = member_with(&d.store, "both", bits).await;
    let kit = d.store.create_user("kit", "Kit").await.unwrap().id;
    let mods = d
        .store
        .create_role("Moderators", Permissions::NONE, false)
        .await
        .unwrap();
    let router = app(d.store.clone());
    let base = format!("/channels/{}/overwrites", d.general);
    write(
        &router,
        &d,
        "PUT",
        &format!("{base}/member/{kit}"),
        Some(json!({ "deny": VIEW })),
    )
    .await;
    write(
        &router,
        &d,
        "PUT",
        &format!("{base}/role/{mods}"),
        Some(json!({ "deny": VIEW })),
    )
    .await;

    let rows = get(&router, &server_only, "action=channel.overwrite_set").await;
    for row in &rows {
        assert_eq!(
            row["detail"],
            json!({ "overwrites_withheld": true }),
            "{row}"
        );
        assert!(row.get("role_names").is_none(), "{row}");
    }
    for query in [
        format!("target={kit}"),
        "q=Kit".into(),
        "q=Moderators".into(),
    ] {
        assert!(
            get(&router, &server_only, &query).await.is_empty(),
            "{query}"
        );
    }
    let by_channel = get(&router, &server_only, &format!("target={}", d.general)).await;
    assert_eq!(by_channel.len(), 2);

    let found = get(&router, &both, &format!("target={kit}")).await;
    assert_eq!(found[0]["detail"]["overwrites"][0]["id"], kit.to_string());
    let found = get(&router, &both, "q=Moderators").await;
    assert_eq!(
        found[0]["role_names"],
        json!({ mods.to_string(): "Moderators" })
    );
}

#[tokio::test]
async fn a_role_row_names_its_role_for_a_reader_without_manage_roles() {
    let d = deployment("slimm-audit-role-names").await;
    let (_, token) = member_with(&d.store, "server", Permissions::MANAGE_SERVER).await;
    let mods = d
        .store
        .create_role("Moderators", Permissions::NONE, false)
        .await
        .unwrap()
        .to_string();
    seed(
        &d,
        d.admin,
        "role.update",
        Some(&mods),
        json!({ "fields": ["permissions"] }),
    )
    .await;
    let router = app(d.store.clone());
    let rows = get(&router, &token, "action=role.update").await;
    assert_eq!(rows[0]["role_names"], json!({ mods.clone(): "Moderators" }));
}

#[tokio::test]
async fn pages_stay_full_over_many_hidden_matches() {
    let d = deployment("slimm-audit-hidden-run").await;
    let (_, token) = member_with(&d.store, "server", Permissions::MANAGE_SERVER).await;
    let secret = d
        .store
        .create_channel("plan-secret", "text")
        .await
        .unwrap()
        .id;
    let everyone = everyone_id(&d.store).await;
    d.store
        .set_role_overwrite(
            secret,
            everyone,
            Permissions::NONE,
            Permissions::VIEW_CHANNEL,
        )
        .await
        .unwrap();
    let open = d
        .store
        .create_channel("plan-open", "text")
        .await
        .unwrap()
        .id;
    let (secret, open) = (secret.to_string(), open.to_string());
    for _ in 0..200 {
        seed(&d, d.admin, "channel.update", Some(&open), json!({})).await;
    }
    for _ in 0..928 {
        seed(
            &d,
            d.admin,
            "channel.update",
            Some(&secret),
            json!({ "name": "plan-secret" }),
        )
        .await;
    }
    let router = app(d.store.clone());
    let first = get(&router, &token, "q=plan&limit=190").await;
    assert_eq!(first.len(), 190);
    let before = &first.last().unwrap()["id"];
    let second = get(
        &router,
        &token,
        &format!("q=plan&limit=190&before={before}"),
    )
    .await;
    assert_eq!(second.len(), 10);
}

#[tokio::test]
async fn racing_writes_each_record_what_they_replaced() {
    let d = deployment("slimm-audit-racing").await;
    let kit = d.store.create_user("kit", "Kit").await.unwrap().id;
    let router = app(d.store.clone());
    let uri = format!("/channels/{}/overwrites/member/{kit}", d.general);
    let writes = (1..=8).map(|n| {
        let body = json!({ "allow": n * 8 });
        write(&router, &d, "PUT", &uri, Some(body))
    });
    futures_util::future::join_all(writes).await;

    let rows = get(
        &router,
        &d.admin_token,
        "action=channel.overwrite_set&limit=50",
    )
    .await;
    let pairs = |key: &str| {
        let mut values: Vec<i64> = rows
            .iter()
            .map(|r| r["detail"]["overwrites"][0][key][0].as_i64().unwrap())
            .collect();
        values.sort_unstable();
        values
    };
    let (mut was, mut now) = (pairs("was"), pairs("now"));
    let held = d.store.channel_overwrites(d.general).await.unwrap();
    let last = held.iter().find(|o| o.target_id == kit.0).unwrap();
    // One chain: every value written was replaced once, bar the one still held.
    was.push(last.allow.bits());
    now.push(0);
    was.sort_unstable();
    now.sort_unstable();
    assert_eq!(was, now);
}

#[tokio::test]
async fn a_category_sync_records_the_change_and_counts_what_it_leaves_out() {
    let d = deployment("slimm-audit-category-sync").await;
    let router = app(d.store.clone());
    let parent = d.store.create_category("Parent").await.unwrap().id;
    let body = json!({ "name": "Child", "parent_id": parent.to_string() });
    let child = created(&router, &d, "/categories", &body).await;
    let mut entries = Vec::new();
    for n in 0..40 {
        let user = d.store.create_user(&format!("u{n}"), "U").await.unwrap().id;
        entries.push(OverwriteBatchEntry {
            target_type: "member",
            target_id: user.0,
            allow: Permissions::VIEW_CHANNEL,
            deny: Permissions::NONE,
        });
    }
    // The child gets rows of its own first, so the parent's do not carry down to it.
    let own = json!({ "overwrites": [
        { "kind": "member", "id": entries[0].target_id.to_string(), "allow": 0, "deny": VIEW },
    ] });
    let uri = format!("/categories/{child}/overwrites");
    write(&router, &d, "PUT", &uri, Some(own)).await;
    d.store
        .set_category_overwrites(d.store.turn().await.unwrap(), parent, &entries)
        .await
        .unwrap();
    write(
        &router,
        &d,
        "POST",
        &format!("/categories/{child}/overwrites/sync"),
        None,
    )
    .await;
    let rows = get(&router, &d.admin_token, "action=category.overwrites_sync").await;
    let detail = &rows[0]["detail"];
    let kept = detail["overwrites"].as_array().unwrap().len();
    let omitted = detail["overwrites_omitted"].as_u64().unwrap();
    assert!(kept > 0 && kept <= 36, "{kept}");
    assert_eq!(kept as u64 + omitted, 40);
}

#[tokio::test]
async fn a_deleted_channels_override_details_are_withheld_from_a_manager() {
    let d = deployment("slimm-audit-deleted-details").await;
    let bits = Permissions::MANAGE_SERVER.union(Permissions::MANAGE_ROLES);
    let (_, token) = member_with(&d.store, "both", bits).await;
    let kit = d.store.create_user("kit", "Kit").await.unwrap().id;
    let gone = d.store.create_channel("gone", "text").await.unwrap().id;
    let router = app(d.store.clone());
    let uri = format!("/channels/{gone}/overwrites/member/{kit}");
    write(&router, &d, "PUT", &uri, Some(json!({ "deny": CONNECT }))).await;
    write(&router, &d, "DELETE", &format!("/channels/{gone}"), None).await;

    let rows = get(&router, &token, "action=channel.overwrite_set").await;
    assert_eq!(rows[0]["detail"], json!({ "overwrites_withheld": true }));
    assert!(
        get(&router, &token, &format!("target={kit}"))
            .await
            .is_empty()
    );
}

#[tokio::test]
async fn category_override_details_need_manage_roles() {
    let d = deployment("slimm-audit-category-roles").await;
    let (_, token) = member_with(&d.store, "server", Permissions::MANAGE_SERVER).await;
    let kit = d.store.create_user("kit", "Kit").await.unwrap().id;
    let category = d.store.create_category("Rooms").await.unwrap().id;
    let router = app(d.store.clone());
    let entries = json!({ "overwrites": [
        { "kind": "member", "id": kit.to_string(), "allow": 0, "deny": CONNECT },
    ] });
    let uri = format!("/categories/{category}/overwrites");
    write(&router, &d, "PUT", &uri, Some(entries)).await;

    let rows = get(&router, &token, "action=category.overwrites").await;
    assert_eq!(rows[0]["detail"], json!({ "overwrites_withheld": true }));
    assert!(
        get(&router, &token, &format!("target={kit}"))
            .await
            .is_empty()
    );
}

#[tokio::test]
async fn a_third_search_at_once_is_told_to_wait() {
    let d = deployment("slimm-audit-search-cap").await;
    for _ in 0..400 {
        seed(&d, d.admin, "space.update", None, json!({ "name": "x" })).await;
    }
    let router = app(d.store.clone());
    for query in ["q=zz", "target=zz"] {
        let uri = format!("/space/audit-log?{query}");
        let searches = (0..10).map(|_| {
            let request = bare("GET", &uri, &d.admin_token);
            router.clone().oneshot(request)
        });
        let mut responses = futures_util::future::join_all(searches)
            .await
            .into_iter()
            .map(|response| response.unwrap());
        let refused = responses
            .find(|r| r.status() == StatusCode::TOO_MANY_REQUESTS)
            .unwrap_or_else(|| panic!("ten of {query} at once"));
        assert!(refused.headers().contains_key("retry-after"));
        assert!(get(&router, &d.admin_token, query).await.is_empty());
    }
}
