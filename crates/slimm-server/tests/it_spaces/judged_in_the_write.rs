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

/// Takes the manager's role.
const DEMOTE: &str = "DELETE FROM member_roles WHERE user_id = ?";

/// Sends the request while the write is held, and runs `change` on the caller before letting go.
async fn while_changed(
    space: &Space,
    change: &str,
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
    sqlx::query(sqlx::AssertSqlSafe(change.to_owned()))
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
        (
            "PUT",
            format!("/members/{member}/removal"),
            Some(json!({ "may_return": true })),
        ),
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
        let status = while_changed(&space, DEMOTE, method, uri.clone(), body).await;
        if status != StatusCode::FORBIDDEN {
            allowed.push(format!("{method} {uri}: {status}"));
        }
    }
    assert!(allowed.is_empty(), "judged before the write: {allowed:#?}");
}

/// The manager's rights without ADMINISTRATOR, which would stand in for any one of them.
async fn without_administrator(space: &Space) {
    let rest = Permissions::ALL.bits() & !Permissions::ADMINISTRATOR.bits();
    let set = sqlx::query("UPDATE roles SET permissions = ? WHERE name = 'high'");
    set.bind(rest).execute(&space.pool).await.unwrap();
}

#[tokio::test]
async fn losing_manage_server_alone_before_the_write_refuses_a_bot_change() {
    let lose = format!(
        "UPDATE roles SET permissions = permissions & ~{} WHERE id IN \
         (SELECT role_id FROM member_roles WHERE user_id = ?)",
        Permissions::MANAGE_SERVER.bits()
    );
    let mut allowed = Vec::new();
    for index in 0..5 {
        let space = space().await;
        without_administrator(&space).await;
        let bot_cases: Vec<Case> = cases(&space, &[])
            .into_iter()
            .filter(|(_, uri, _)| uri.starts_with("/bots"))
            .collect();
        let (method, uri, body) = bot_cases[index].clone();
        let status = while_changed(&space, &lose, method, uri.clone(), body).await;
        if status != StatusCode::FORBIDDEN {
            allowed.push(format!("{method} {uri}: {status}"));
        }
    }
    assert!(allowed.is_empty(), "judged before the write: {allowed:#?}");
}

#[tokio::test]
async fn a_timeout_or_ended_session_before_the_write_refuses_the_change() {
    for (change, expected) in [
        (
            "UPDATE sessions SET revoked_at = 1 WHERE user_id = ?",
            StatusCode::UNAUTHORIZED,
        ),
        (
            "INSERT INTO member_timeouts (user_id, until, issued_at) VALUES (?, 9999999999999, 1)",
            StatusCode::FORBIDDEN,
        ),
    ] {
        let space = space().await;
        without_administrator(&space).await;
        let body = json!({ "username": "second", "permissions": 0 });
        let status = while_changed(&space, change, "POST", "/bots".into(), Some(body)).await;
        assert_eq!(status, expected, "{change}");
    }
}

#[tokio::test]
async fn a_bots_role_changed_before_the_write_refuses_the_new_bot() {
    let space = space().await;
    without_administrator(&space).await;
    let change = format!(
        "UPDATE roles SET permissions = {} WHERE is_bots_role = 1 AND ? IS NOT NULL",
        Permissions::MANAGE_MESSAGES.bits()
    );
    let body = json!({ "username": "second", "permissions": 0 });
    let status = while_changed(&space, &change, "POST", "/bots".into(), Some(body)).await;
    assert_eq!(status, StatusCode::CONFLICT);
}

#[tokio::test]
async fn a_caller_without_the_right_is_refused_without_waiting_for_the_write() {
    let space = space().await;
    let order = [space.low.to_string()];
    let nobody = register_account(&space.store, "nobody").await;
    call_as(&space.app, "GET", "/roles", &nobody.token, None).await;
    let _held = space.pool.begin_with("BEGIN IMMEDIATE").await.unwrap();
    for (method, uri, body) in cases(&space, &order) {
        let asked = call_as(&space.app, method, &uri, &nobody.token, body);
        let answered = tokio::time::timeout(Duration::from_secs(2), asked).await;
        let (status, _) = answered.unwrap_or_else(|_| panic!("{method} {uri} waits for the write"));
        assert_eq!(status, StatusCode::FORBIDDEN, "{method} {uri}");
    }
}

/// One route of each file whose change the manager may make in a channel, category or webhook.
async fn cases_in_a_channel(space: &Space) -> Vec<Case> {
    let make = async |uri: &str, body: Value| {
        let (status, made) =
            call_as(&space.app, "POST", uri, &space.manager.token, Some(body)).await;
        assert!(status.is_success(), "{uri}: {status} {made}");
        let id = made["id"].as_str().or(made["webhook"]["id"].as_str());
        id.expect("an id").to_owned()
    };
    let new_id = || uuid::Uuid::now_v7().to_string();
    let category = make("/categories", json!({ "name": "group" })).await;
    let channel = make("/channels", json!({ "name": "general" })).await;
    let private = format!("/channels/{channel}/private-threads");
    let thread = make(&private, json!({ "id": new_id(), "name": "aside" })).await;
    let message = new_id();
    let post = json!({ "id": message, "content": "hello" });
    make(&format!("/channels/{channel}/messages"), post).await;
    let hook = json!({ "channel_id": channel, "label": "news" });
    let hook = make("/webhooks", hook).await;
    let (member, low, bot) = (space.member, space.low, space.bot);
    let one = json!({ "allow": 0, "deny": 0 });
    let none = json!({ "overwrites": [] });
    let silence = json!({ "muted": true, "deafened": false });
    vec![
        (
            "PUT",
            format!("/channels/{channel}/overwrites/role/{low}"),
            Some(one),
        ),
        (
            "PUT",
            format!("/categories/{category}/overwrites"),
            Some(none),
        ),
        ("DELETE", format!("/messages/{message}/reactions"), None),
        (
            "POST",
            private,
            Some(json!({ "id": new_id(), "name": "second" })),
        ),
        (
            "PUT",
            format!("/channels/{thread}/thread-members/{member}"),
            None,
        ),
        ("DELETE", format!("/webhooks/{hook}/avatar"), None),
        ("DELETE", format!("/bots/{bot}/avatar"), None),
        (
            "PUT",
            format!("/members/{member}/voice-silence"),
            Some(silence),
        ),
    ]
}

#[tokio::test]
async fn a_session_ended_before_the_write_refuses_a_change_in_a_channel_too() {
    let space = space().await;
    let mut wrong = Vec::new();
    for (method, uri, body) in cases_in_a_channel(&space).await {
        let end = "UPDATE sessions SET revoked_at = 1 WHERE user_id = ?";
        let status = while_changed(&space, end, method, uri.clone(), body).await;
        if status != StatusCode::UNAUTHORIZED {
            wrong.push(format!("{method} {uri}: {status}"));
        }
        let again = "UPDATE sessions SET revoked_at = NULL WHERE user_id = ?";
        let again = sqlx::query(again).bind(space.manager.id);
        again.execute(&space.pool).await.unwrap();
    }
    assert!(wrong.is_empty(), "session not asked again: {wrong:#?}");
}
