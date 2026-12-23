// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Filtering `/space/audit-log`: each filter alone and combined, full pages, and that nothing a
//! reader cannot see can be found through any of them.

use std::collections::HashSet;
use std::path::Path;

use axum::Router;
use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::http::admin_audit::{AUDITED_ROUTES, GROUPS, UNROUTED_ACTIONS};
use slimm_server::ids::{ChannelId, RoleId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::store::Store;
use tower::ServiceExt;

use crate::admin_audit_hardening::{Deployment, bare, deployment, member_with};
use crate::support::app::{app, json_body};

#[test]
fn every_audited_action_is_in_a_group_and_every_grouped_action_is_audited() {
    let recorded: HashSet<&str> = AUDITED_ROUTES
        .iter()
        .map(|route| route.action)
        .chain(UNROUTED_ACTIONS.iter().copied())
        .collect();
    let grouped: HashSet<&str> = GROUPS
        .iter()
        .flat_map(|(_, actions)| actions.iter().copied())
        .collect();
    let missing: Vec<_> = recorded.difference(&grouped).collect();
    assert!(
        missing.is_empty(),
        "add to GROUPS (http/admin_audit/groups.rs): {missing:?}"
    );
    let unknown: Vec<_> = grouped.difference(&recorded).collect();
    assert!(
        unknown.is_empty(),
        "grouped but never recorded: {unknown:?}"
    );
}

/// A direct `record_admin_change*` call with an action literal that the groups table lacks.
#[test]
fn every_action_recorded_outside_the_middleware_is_listed() {
    let mut pending = vec![Path::new(env!("CARGO_MANIFEST_DIR")).join("src")];
    let mut strays = Vec::new();
    while let Some(dir) = pending.pop() {
        for entry in std::fs::read_dir(dir).unwrap() {
            let path = entry.unwrap().path();
            if path.is_dir() {
                pending.push(path);
                continue;
            }
            if path.extension().is_none_or(|e| e != "rs") {
                continue;
            }
            let source = std::fs::read_to_string(&path).unwrap();
            for call in source.split("record_admin_change").skip(1) {
                let call = call.split(';').next().unwrap_or_default();
                for literal in call.split('"').skip(1).step_by(2) {
                    let action_shaped = literal.contains('.')
                        && literal
                            .chars()
                            .all(|c| c.is_ascii_lowercase() || c == '_' || c == '.');
                    if action_shaped && !UNROUTED_ACTIONS.contains(&literal) {
                        strays.push(format!("{}: {literal}", path.display()));
                    }
                }
            }
        }
    }
    assert!(
        strays.is_empty(),
        "add to UNROUTED_ACTIONS and GROUPS: {strays:?}"
    );
}

pub(crate) async fn seed(
    d: &Deployment,
    actor: UserId,
    action: &str,
    target: Option<&str>,
    detail: Value,
) {
    d.store
        .record_admin_change(actor, action, target, &detail.to_string())
        .await
        .unwrap();
}

pub(crate) async fn get(router: &Router, token: &str, query: &str) -> Vec<Value> {
    let response = router
        .clone()
        .oneshot(bare("GET", &format!("/space/audit-log?{query}"), token))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK, "{query}");
    json_body(response).await.as_array().unwrap().clone()
}

async fn status(router: &Router, token: &str, query: &str) -> StatusCode {
    router
        .clone()
        .oneshot(bare("GET", &format!("/space/audit-log?{query}"), token))
        .await
        .unwrap()
        .status()
}

pub async fn everyone_id(store: &Store) -> RoleId {
    let roles = store.list_roles().await.unwrap();
    roles.into_iter().find(|r| r.is_everyone).unwrap().id
}

fn actions(rows: &[Value]) -> Vec<&str> {
    rows.iter().map(|r| r["action"].as_str().unwrap()).collect()
}

async fn channel(d: &Deployment, name: &str) -> ChannelId {
    d.store.create_channel(name, "text").await.unwrap().id
}

#[tokio::test]
async fn actor_action_group_target_time_and_text_each_narrow_and_combine() {
    let d = deployment("slimm-audit-filters").await;
    let zoe = d.store.create_user("zoe", "Zoé Admin").await.unwrap().id;
    let voice = channel(&d, "Lounge").await.to_string();
    let role = d
        .store
        .create_role("Moderators", Permissions::NONE, false)
        .await
        .unwrap()
        .to_string();
    seed(&d, d.admin, "module.install", Some("word-guess"), json!({})).await;
    seed(
        &d,
        zoe,
        "channel.update",
        Some(&voice),
        json!({ "name": "old lounge", "fields": ["name"] }),
    )
    .await;
    seed(
        &d,
        d.admin,
        "role.assign",
        Some(&zoe.to_string()),
        json!({ "params": { "role_id": role } }),
    )
    .await;
    seed(
        &d,
        zoe,
        "channel.overwrite_set",
        Some(&voice),
        json!({ "overwrites": [{ "kind": "role", "id": role, "was": [0, 0], "now": [0, 2] }] }),
    )
    .await;
    let router = app(d.store.clone());
    let t = &d.admin_token;

    let by_actor = get(&router, t, &format!("actor={zoe}")).await;
    assert_eq!(
        actions(&by_actor),
        ["channel.overwrite_set", "channel.update"]
    );
    let by_action = get(&router, t, "action=module.install&action=role.assign").await;
    assert_eq!(actions(&by_action), ["role.assign", "module.install"]);
    let by_group = get(&router, t, "group=permissions&group=modules").await;
    assert_eq!(
        actions(&by_group),
        ["channel.overwrite_set", "module.install"]
    );
    let by_channel = get(&router, t, &format!("target={voice}")).await;
    assert_eq!(
        actions(&by_channel),
        ["channel.overwrite_set", "channel.update"]
    );
    let by_role = get(&router, t, &format!("target={role}")).await;
    assert_eq!(actions(&by_role), ["channel.overwrite_set", "role.assign"]);
    assert_eq!(
        actions(&get(&router, t, "target=word-guess").await),
        ["module.install"]
    );
    // Accent and case do not matter, and wildcards are only text.
    assert_eq!(get(&router, t, "q=zOE").await.len(), 3);
    assert_eq!(
        actions(&get(&router, t, "q=WORD-gu").await),
        ["module.install"]
    );
    assert_eq!(get(&router, t, "q=moderators").await.len(), 2);
    assert_eq!(get(&router, t, "q=old%20loun").await.len(), 1);
    assert_eq!(get(&router, t, "q=%25").await.len(), 0);
    assert_eq!(get(&router, t, "q=_").await.len(), 0);
    // An app that puts an action into words with the text in them names it; alone it finds nothing.
    let said = "q=WORD-gu&text_actions=role.assign,role.create";
    let by_sentence = get(&router, t, said).await;
    assert_eq!(actions(&by_sentence), ["role.assign", "module.install"]);
    let narrowed = get(&router, t, &format!("{said}&group=modules")).await;
    assert_eq!(actions(&narrowed), ["module.install"]);

    let all = get(&router, t, "").await;
    let middle = all[2]["created_at"].as_i64().unwrap();
    for row in get(&router, t, &format!("after_time={middle}")).await {
        assert!(row["created_at"].as_i64().unwrap() >= middle);
    }
    for row in get(&router, t, &format!("before_time={middle}")).await {
        assert!(row["created_at"].as_i64().unwrap() < middle);
    }

    let combined = get(
        &router,
        t,
        &format!("actor={zoe}&group=permissions&target={voice}&q=lounge&after_time=0"),
    )
    .await;
    assert_eq!(actions(&combined), ["channel.overwrite_set"]);
    assert!(
        get(&router, t, &format!("actor={}&target={voice}", d.admin))
            .await
            .is_empty()
    );

    assert_eq!(
        status(&router, t, "group=nonsense").await,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        status(&router, t, "actor=zoe").await,
        StatusCode::BAD_REQUEST
    );
    let long = "a".repeat(101);
    assert_eq!(
        status(&router, t, &format!("q={long}")).await,
        StatusCode::BAD_REQUEST
    );
}

#[tokio::test]
async fn a_closed_account_cannot_be_found_by_its_name() {
    let d = deployment("slimm-audit-closed").await;
    let gone = d.store.create_user("gil", "Gilbert").await.unwrap().id;
    let nick = d.store.create_user("nia", "Nia").await.unwrap().id;
    d.store
        .set_nickname(nick, "Sparrow", d.admin)
        .await
        .unwrap();
    seed(
        &d,
        d.admin,
        "role.assign",
        Some(&gone.to_string()),
        json!({}),
    )
    .await;
    seed(&d, nick, "space.update", None, json!({})).await;
    let router = app(d.store.clone());
    let t = &d.admin_token;
    assert_eq!(get(&router, t, "q=gilbert").await.len(), 1);
    assert_eq!(get(&router, t, "q=sparrow").await.len(), 1);
    d.store.delete_account(gone).await.unwrap();
    assert!(get(&router, t, "q=gilbert").await.is_empty());
}

#[tokio::test]
async fn a_filtered_page_is_full_until_the_log_ends() {
    let d = deployment("slimm-audit-paging").await;
    let (_, manager) = member_with(&d.store, "manager", Permissions::MANAGE_SERVER).await;
    let secret = channel(&d, "secret").await;
    d.store
        .set_role_overwrite(
            secret,
            everyone_id(&d.store).await,
            Permissions::NONE,
            Permissions::VIEW_CHANNEL,
        )
        .await
        .unwrap();
    let open = channel(&d, "open").await.to_string();
    let secret = secret.to_string();
    for _ in 0..30 {
        seed(&d, d.admin, "channel.update", Some(&open), json!({})).await;
        for _ in 0..40 {
            seed(
                &d,
                d.admin,
                "channel.update",
                Some(&secret),
                json!({ "name": "secret" }),
            )
            .await;
        }
    }
    let router = app(d.store.clone());

    let mut before = String::new();
    let mut pages = Vec::new();
    loop {
        let page = get(&router, &manager, &format!("q=open&limit=12{before}")).await;
        pages.push(page.len());
        if page.len() < 12 {
            break;
        }
        before = format!("&before={}", page.last().unwrap()["id"]);
    }
    assert_eq!(pages, [12, 12, 6]);
    let targeted = get(&router, &manager, &format!("target={open}&limit=25")).await;
    assert_eq!(targeted.len(), 25);
}

#[tokio::test]
async fn a_hidden_row_is_not_findable_by_anything_it_hides() {
    let d = deployment("slimm-audit-hidden").await;
    let (_, manager) = member_with(&d.store, "manager", Permissions::MANAGE_SERVER).await;
    let everyone = everyone_id(&d.store).await;
    let target_member = d.store.create_user("kit", "Kit").await.unwrap().id;
    let hidden = channel(&d, "vault-room").await;
    d.store
        .set_role_overwrite(
            hidden,
            everyone,
            Permissions::NONE,
            Permissions::VIEW_CHANNEL,
        )
        .await
        .unwrap();
    let category = d.store.create_category("Quiet wing").await.unwrap().id;
    d.store
        .set_category_overwrites(
            d.store.turn().await.unwrap(),
            category,
            &[slimm_server::store::OverwriteBatchEntry {
                target_type: "role",
                target_id: everyone.0,
                allow: Permissions::NONE,
                deny: Permissions::VIEW_CHANNEL,
            }],
        )
        .await
        .unwrap();
    let id = hidden.to_string();
    seed(
        &d,
        d.admin,
        "channel.overwrite_set",
        Some(&id),
        json!({ "name": "vault-room", "params": { "kind": "member", "id": target_member.to_string() },
                "overwrites": [{ "kind": "member", "id": target_member.to_string(), "was": [0, 0], "now": [0, 2] }] }),
    )
    .await;
    seed(
        &d,
        d.admin,
        "category.update",
        Some(&category.to_string()),
        json!({ "name": "Quiet wing" }),
    )
    .await;
    seed(
        &d,
        d.admin,
        "invite.revoke",
        Some("SECRETCODE99"),
        json!({}),
    )
    .await;
    let router = app(d.store.clone());

    for query in [
        format!("target={id}"),
        format!("target={target_member}"),
        format!("target={category}"),
        format!("target={id}&actor={}", d.admin),
        "q=vault".to_owned(),
        "q=Quiet".to_owned(),
        "q=Kit".to_owned(),
        format!("q=vault&target={id}"),
        "target=SECRETCODE99".to_owned(),
        "q=SECRETCODE99".to_owned(),
    ] {
        let rows = get(&router, &manager, &query).await;
        assert!(rows.is_empty(), "{query}: {rows:?}");
    }
    // What the unfiltered log already shows still filters, with the detail still hidden.
    for query in [
        format!("actor={}", d.admin),
        "group=permissions".to_owned(),
        "action=category.update".to_owned(),
        "after_time=0".to_owned(),
        "q=Root".to_owned(),
    ] {
        let rows = get(&router, &manager, &query).await;
        assert!(!rows.is_empty(), "{query}");
        for row in rows {
            let text = row["detail"].to_string();
            assert!(
                !text.contains("vault") && !text.contains("Quiet"),
                "{query}: {text}"
            );
        }
    }
    let as_admin = get(&router, &d.admin_token, "q=vault").await;
    assert_eq!(as_admin.len(), 1);
    assert_eq!(
        get(&router, &d.admin_token, &format!("target={target_member}"))
            .await
            .len(),
        1
    );
}

#[tokio::test]
async fn an_old_override_row_is_found_by_whose_it_was() {
    let d = deployment("slimm-audit-old-override").await;
    let kit = d.store.create_user("kit", "Kit").await.unwrap().id;
    let hall = channel(&d, "hall").await.to_string();
    let params = json!({ "params": { "kind": "member", "id": kit.to_string() } });
    seed(&d, d.admin, "channel.overwrite_clear", Some(&hall), params).await;
    let router = app(d.store.clone());
    for query in [format!("target={kit}"), "q=kit".to_owned()] {
        let found = get(&router, &d.admin_token, &query).await;
        assert_eq!(actions(&found), ["channel.overwrite_clear"], "{query}");
    }
}

#[tokio::test]
async fn a_private_thread_is_named_only_to_who_sees_it() {
    let d = deployment("slimm-audit-private-thread").await;
    let (_, outside) = member_with(&d.store, "outside", Permissions::MANAGE_SERVER).await;
    let (inside_id, inside) = member_with(&d.store, "inside", Permissions::MANAGE_SERVER).await;
    let thread = slimm_server::store::NewPrivateThread {
        id: ChannelId(uuid::Uuid::now_v7()),
        under: channel(&d, "lobby").await,
        name: "vault-plans",
        slow_mode_seconds: 0,
        by: inside_id,
        invitable: false,
    };
    let id = thread.id.to_string();
    let turn = d.store.turn().await.unwrap();
    assert!(d.store.start_private_thread(turn, thread).await.is_ok());
    let made = json!({ "name": "vault-plans" });
    seed(&d, inside_id, "channel.private_thread", Some(&id), made).await;
    let router = app(d.store.clone());

    assert!(get(&router, &outside, "q=vault").await.is_empty());
    assert!(
        get(&router, &outside, &format!("target={id}"))
            .await
            .is_empty()
    );
    let shown = get(&router, &outside, "").await;
    assert_eq!(shown[0]["detail"], json!({ "redacted": true }));
    let theirs = get(&router, &inside, "q=vault").await;
    assert_eq!(theirs[0]["detail"]["name"], "vault-plans");
}
