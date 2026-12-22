// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The routes of an administrator, and the token that must never come out of them.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_fake_discord::Spec;
use slimm_fake_discord::rest::TOKEN;
use slimm_server::permissions::Permissions;

use super::world::Side;
use crate::support::app::call_as;

/// With the address, since that is what the server's owner is asked to agree to.
const BEGIN: &str = "https://space.example/discord-import";

/// Somebody signed in whose one role has these rights.
async fn token_with(side: &Side, rights: Permissions) -> String {
    let store = &side.state.store;
    let who = store.create_user("asker", "Asker").await.unwrap().id;
    let role = store.create_role("asker", rights, false).await.unwrap();
    sqlx::query("INSERT INTO member_roles (user_id, role_id) VALUES (?, ?)")
        .bind(who)
        .bind(role)
        .execute(&side.pool)
        .await
        .unwrap();
    store.open_session(who, "cli").await.unwrap().access_token
}

async fn ask(
    side: &Side,
    token: &str,
    (method, path): (&str, &str),
    body: Value,
) -> (StatusCode, Value) {
    let app = slimm_server::http::router(side.state.clone());
    let body = (!body.is_null()).then_some(body);
    call_as(&app, method, path, token, body).await
}

#[tokio::test(flavor = "multi_thread")]
async fn only_administrators_reach_any_of_it() {
    let side = Side::new(
        "import-api-rights",
        Spec {
            messages: 300,
            ..Spec::default()
        },
    )
    .await;
    let rights = Permissions::ALL.remove(Permissions::ADMINISTRATOR);
    let token = token_with(&side, rights).await;
    let somebody = format!("/discord-import/people/{}", side.admin);
    for route in [
        ("GET", "/discord-import"),
        ("POST", "/discord-import"),
        ("DELETE", "/discord-import"),
        ("POST", "/discord-import/code"),
        ("GET", "/discord-import/channels"),
        ("POST", "/discord-import/start"),
        ("POST", "/discord-import/pause"),
        ("POST", "/discord-import/removal"),
        ("PUT", "/discord-import/names"),
        ("DELETE", somebody.as_str()),
    ] {
        let body = json!({ "token": TOKEN, "shown": true, "guild_name": "x" });
        let (status, _) = ask(&side, &token, route, body).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{route:?}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn the_token_is_sealed_never_shown_and_deleted_at_the_end() {
    let side = Side::new(
        "import-api-token",
        Spec {
            messages: 300,
            ..Spec::default()
        },
    )
    .await;
    let token = token_with(&side, Permissions::ADMINISTRATOR).await;

    let (status, refused) = ask(
        &side,
        &token,
        ("POST", BEGIN),
        json!({ "token": "not.the.token" }),
    )
    .await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert!(!refused.to_string().contains("not.the.token"));

    let nameless = ("POST", "/discord-import");
    let (status, _) = ask(&side, &token, nameless, json!({ "token": TOKEN })).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);

    let (status, begun) = ask(&side, &token, ("POST", BEGIN), json!({ "token": TOKEN })).await;
    assert_eq!(status, StatusCode::CREATED, "{begun}");
    assert_eq!(begun["state"], "waiting");
    assert_eq!(begun["space"], "https://space.example");
    let kept: String =
        sqlx::query_scalar("SELECT token FROM discord_imports WHERE token IS NOT NULL")
            .fetch_one(&side.pool)
            .await
            .unwrap();
    assert!(!kept.contains(TOKEN));
    let (_, shown) = ask(&side, &token, ("GET", "/discord-import"), Value::Null).await;
    let (_, log) = ask(&side, &token, ("GET", "/space/audit-log"), Value::Null).await;
    for answer in [&begun, &shown, &log] {
        assert!(!answer.to_string().contains(TOKEN), "{answer}");
    }
    assert!(log.to_string().contains("discord_import.begin"), "{log}");

    let (status, over) = ask(&side, &token, ("DELETE", "/discord-import"), Value::Null).await;
    assert_eq!(
        (status, &over["state"]),
        (StatusCode::OK, &json!("cancelled"))
    );
    let left = side
        .count("SELECT COUNT(*) FROM discord_imports WHERE token IS NOT NULL")
        .await;
    assert_eq!(left, 0);
}
