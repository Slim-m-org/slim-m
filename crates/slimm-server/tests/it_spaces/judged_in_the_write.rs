// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A change and the taking away of the right to make it, run at once: the change is judged in its
//! own write, so whichever stores first, the answer follows what is true when it is stored.
//!
//! The test holds the write, sends the request, takes the caller's role away and only then lets go.

use std::time::Duration;

use axum::Router;
use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::config::Config;
use slimm_server::db;
use slimm_server::ids::{RoleId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::store::Store;

use crate::support;
use support::app::{Account, call_as, register_account};

const PASSWORD: &str = "a long enough password";

struct Space {
    app: Router,
    pool: sqlx::SqlitePool,
    store: Store,
    /// Holds every permission, below nobody but the owner.
    manager: Account,
    /// The same rights without a password, whose check would itself wait for the write.
    machine: Account,
    member: UserId,
    low: RoleId,
    bot: UserId,
    _guard: support::TestDbGuard,
}

async fn space() -> Space {
    let (path, guard) = support::TestDbGuard::new("slimm-judged-in-write");
    let config = Config {
        port: 0,
        database_path: path,
        hash_concurrency: 2,
        ..Config::default()
    };
    let pool = db::connect(&config).await.expect("connect + migrate");
    let store = Store::new(pool.clone());
    let state = support::app::state(store.clone());
    let hash = state.auth.hash_password(PASSWORD.into()).await.unwrap();
    let owner = register_account(&store, "owner").await;
    let manager = store
        .create_account("manager", "Manager", &hash)
        .await
        .unwrap();
    let token = store.open_session(manager.id, "cli").await.unwrap();
    let member = register_account(&store, "member").await.id;
    let high = store
        .create_role("high", Permissions::ADMINISTRATOR, false)
        .await
        .unwrap();
    store.assign_role(manager.id, high).await.unwrap();
    // A new role goes to the bottom, so this one, made second, sits below the manager's.
    let low = store
        .create_role("low", Permissions::NONE, false)
        .await
        .unwrap();
    let machine = store
        .create_bot("machine", "Machine", Permissions::NONE, owner.id)
        .await
        .unwrap();
    store.assign_role(machine.bot.user_id, high).await.unwrap();
    let bot = store
        .create_bot("helper", "Helper", Permissions::NONE, owner.id)
        .await
        .unwrap()
        .bot
        .user_id;
    Space {
        app: slimm_server::http::router(state),
        pool,
        store,
        manager: Account {
            id: manager.id,
            token: token.access_token,
        },
        machine: Account {
            id: machine.bot.user_id,
            token: machine.token,
        },
        member,
        low,
        bot,
        _guard: guard,
    }
}

/// Sends the request while the write is held, and takes the manager's role before letting go.
async fn while_demoted(
    space: &Space,
    method: &'static str,
    uri: String,
    body: Option<Value>,
) -> StatusCode {
    let caller = match uri.starts_with("/admin/") {
        true => &space.machine,
        false => &space.manager,
    };
    // A token's first use is itself a write, which would wait before anything is judged.
    call_as(&space.app, "GET", "/roles", &caller.token, None).await;
    let mut held = space.pool.begin_with("BEGIN IMMEDIATE").await.unwrap();
    let (app, token) = (space.app.clone(), caller.token.clone());
    let request = tokio::spawn(async move { call_as(&app, method, &uri, &token, body).await.0 });
    tokio::time::sleep(Duration::from_millis(400)).await;
    sqlx::query("DELETE FROM member_roles WHERE user_id = ?")
        .bind(caller.id)
        .execute(&mut *held)
        .await
        .unwrap();
    held.commit().await.unwrap();
    request.await.unwrap()
}

type Case = (&'static str, String, Option<Value>);

fn cases(space: &Space, order: &[String]) -> Vec<Case> {
    let (member, low, bot) = (space.member, space.low, space.bot);
    let grant = format!("/roles/{low}/module-permissions/absent/use");
    let held = format!("/members/{member}/roles/{low}");
    let minute = json!({ "duration_seconds": 60 });
    let password = json!({ "password": PASSWORD });
    vec![
        (
            "POST",
            "/roles".into(),
            Some(json!({ "name": "new", "permissions": 0 })),
        ),
        (
            "PATCH",
            format!("/roles/{low}"),
            Some(json!({ "name": "renamed" })),
        ),
        ("DELETE", format!("/roles/{low}"), None),
        ("PUT", held.clone(), None),
        ("DELETE", held, None),
        (
            "PATCH",
            "/roles/reorder".into(),
            Some(json!({ "role_ids": order })),
        ),
        ("PUT", format!("/members/{member}/timeout"), Some(minute)),
        ("DELETE", format!("/members/{member}/timeout"), None),
        ("PUT", format!("/members/{member}/removal"), None),
        ("DELETE", format!("/members/{member}/removal"), None),
        ("DELETE", format!("/members/{member}/account"), None),
        (
            "PUT",
            format!("/members/{member}/nickname"),
            Some(json!({ "nickname": "Nick" })),
        ),
        ("DELETE", format!("/members/{member}/nickname"), None),
        (
            "POST",
            "/members/bulk-removal".into(),
            Some(json!({ "user_ids": [member.to_string()] })),
        ),
        (
            "POST",
            "/members/bulk-timeout".into(),
            Some(json!({ "user_ids": [member.to_string()], "duration_seconds": 60 })),
        ),
        ("POST", format!("/admin/users/{member}/reset-code"), None),
        ("DELETE", format!("/admin/users/{member}/totp"), None),
        (
            "POST",
            "/bots".into(),
            Some(json!({ "username": "second", "permissions": 0 })),
        ),
        ("POST", format!("/bots/{bot}/revoke"), None),
        ("POST", format!("/bots/{bot}/token"), Some(password)),
        (
            "PATCH",
            format!("/bots/{bot}/permissions"),
            Some(json!({ "permissions": 0 })),
        ),
        (
            "PATCH",
            format!("/bots/{bot}/prefix"),
            Some(json!({ "prefix": "?" })),
        ),
        ("PUT", grant.clone(), None),
        ("DELETE", grant, None),
        (
            "POST",
            "/invites".into(),
            Some(json!({ "role_grant": low.to_string() })),
        ),
    ]
}

#[tokio::test]
async fn a_right_taken_away_before_the_write_refuses_the_change() {
    let probe = space().await;
    let count = cases(&probe, &[]).len();
    let mut allowed = Vec::new();
    for index in 0..count {
        let space = space().await;
        let order: Vec<String> = space
            .store
            .list_roles()
            .await
            .unwrap()
            .into_iter()
            .filter(|role| !role.is_everyone)
            .map(|role| role.id.to_string())
            .collect();
        let (method, uri, body) = cases(&space, &order).swap_remove(index);
        let status = while_demoted(&space, method, uri.clone(), body).await;
        if status != StatusCode::FORBIDDEN {
            allowed.push(format!("{method} {uri}: {status}"));
        }
    }
    assert!(allowed.is_empty(), "judged before the write: {allowed:#?}");
}
