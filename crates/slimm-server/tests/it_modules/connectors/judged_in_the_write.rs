// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A connector's install and token reissue are judged in their own write, and hold nobody up.

use std::time::{Duration, Instant};

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::permissions::Permissions;

use super::harness::{ID, World, world};
use crate::support::app::{Account, register_account};

/// A caller with every right but ADMINISTRATOR, from a role called `ops`.
async fn operator(w: &World) -> Account {
    let account = register_account(&w.store, "ops").await;
    let rest = Permissions::ALL.bits() & !Permissions::ADMINISTRATOR.bits();
    let role = w.store.create_role("ops", Permissions::NONE, false);
    let role = role.await.unwrap();
    let set = sqlx::query("UPDATE roles SET permissions = ? WHERE name = 'ops'");
    set.bind(rest).execute(&w.pool).await.unwrap();
    w.store.assign_role(account.id, role).await.unwrap();
    account
}

fn lose(right: Permissions) -> String {
    let bits = right.bits();
    format!("UPDATE roles SET permissions = permissions & ~{bits} WHERE name = 'ops'")
}

async fn install_body(w: &World, approved: Permissions) -> Value {
    let (_, shown) = w
        .as_owner("GET", &format!("/space/dock/modules/{ID}"), None)
        .await;
    json!({
        "version": shown["version"],
        "reviewed_digest": shown["review_digest"],
        "approved_connector_permissions": approved.bits(),
    })
}

/// Sends the request while the write is held, and runs `change` before letting go.
async fn while_changed(
    w: &World,
    caller: &Account,
    path: &str,
    body: Option<Value>,
    change: &str,
) -> StatusCode {
    // A token's first use is itself a write, which would wait before anything is judged.
    w.as_token(&caller.token, "GET", "/roles", None).await;
    let mut held = w.pool.begin_with("BEGIN IMMEDIATE").await.unwrap();
    let uri = format!("/space/dock/modules/{ID}/{path}");
    let asked = w.as_token(&caller.token, "POST", &uri, body);
    let meanwhile = async {
        tokio::time::sleep(Duration::from_millis(600)).await;
        sqlx::query(sqlx::AssertSqlSafe(change.to_owned()))
            .execute(&mut *held)
            .await
            .unwrap();
        held.commit().await.unwrap();
    };
    tokio::join!(asked, meanwhile).0.0
}

#[tokio::test]
async fn an_install_is_refused_when_a_right_it_needs_goes_before_the_write() {
    for right in [Permissions::MANAGE_SERVER, Permissions::MANAGE_MESSAGES] {
        let w = world("slimm-conn-judged-install", &["manage_messages"]).await;
        let ops = operator(&w).await;
        let body = install_body(&w, Permissions::MANAGE_MESSAGES).await;
        let status = while_changed(&w, &ops, "install", Some(body), &lose(right)).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{right:?}");
        assert!(w.store.installed_module(ID).await.unwrap().is_none());
    }
}

#[tokio::test]
async fn a_reissue_is_refused_when_things_change_before_the_write() {
    let principal_loses = "UPDATE roles SET permissions = 0 WHERE id IN (SELECT role_id FROM \
         member_roles WHERE user_id IN (SELECT bot_user_id FROM installed_modules))";
    for (change, expected) in [
        (lose(Permissions::MANAGE_SERVER), StatusCode::FORBIDDEN),
        (principal_loses.to_owned(), StatusCode::CONFLICT),
    ] {
        let w = world("slimm-conn-judged-reissue", &["manage_messages"]).await;
        let ops = operator(&w).await;
        let token = w.installed(Permissions::MANAGE_MESSAGES.bits()).await;
        let status = while_changed(&w, &ops, "connector-token", None, &change).await;
        assert_eq!(status, expected, "{change}");
        assert!(w.store.authenticate_bot(&token).await.unwrap().is_some());
    }
}

#[tokio::test]
async fn a_connector_installs_and_is_rekeyed_with_one_connection() {
    let w = world("slimm-conn-judged-one", &["view_channel"]).await;
    let ops = operator(&w).await;
    let body = install_body(&w, Permissions::VIEW_CHANNEL).await;
    w.as_token(&ops.token, "GET", "/roles", None).await;
    let mut taken = Vec::new();
    for _ in 1..w.store.pool_stats().max {
        taken.push(w.store.begin_read().await.unwrap());
    }
    for (path, body) in [("install", Some(body)), ("connector-token", None)] {
        let from = Instant::now();
        let uri = format!("/space/dock/modules/{ID}/{path}");
        let (status, said) = w.as_token(&ops.token, "POST", &uri, body).await;
        assert!(status.is_success(), "{path} {status} {said}");
        assert!(from.elapsed() < Duration::from_secs(3), "{path}");
    }
}
