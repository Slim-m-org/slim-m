// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The routes of an administrator, and the token that must never come out of them.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_discord::ids::Kind;
use slimm_fake_discord::Spec;
use slimm_fake_discord::rest::TOKEN;
use slimm_server::discord::import::Options;
use slimm_server::permissions::Permissions;

use super::world::Side;
use crate::support::app::call_as;

/// With the address, since that is what the server's owner is asked to agree to.
const BEGIN: &str = "https://space.example/discord-import";

/// Somebody signed in whose one role has these rights.
pub async fn token_with(side: &Side, rights: Permissions) -> String {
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

pub async fn owner(side: &Side) -> String {
    let session = side.state.store.open_session(side.admin, "cli").await;
    session.unwrap().access_token
}

pub async fn ask(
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
    let gone = format!("/discord-import/gone/{}", uuid::Uuid::now_v7());
    let code = format!("{somebody}/claim-code");
    for route in [
        ("GET", "/discord-import"),
        ("POST", "/discord-import"),
        ("DELETE", "/discord-import"),
        ("POST", "/discord-import/code"),
        ("POST", "/discord-import/token"),
        ("GET", "/discord-import/channels"),
        ("POST", "/discord-import/start"),
        ("POST", "/discord-import/pause"),
        ("POST", "/discord-import/removal"),
        ("PUT", "/discord-import/names"),
        ("DELETE", somebody.as_str()),
        ("POST", code.as_str()),
        ("POST", gone.as_str()),
    ] {
        let body = json!({ "token": TOKEN, "shown": true, "guild_name": "x", "question": 1, "delete": true });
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
    side.with_keeper().await;
    let token = owner(&side).await;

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

#[tokio::test(flavor = "multi_thread")]
async fn moving_a_server_is_for_the_owner_of_the_space_alone() {
    let spec = Spec {
        messages: 300,
        ..Spec::default()
    };
    let side = Side::new("import-api-owner", spec).await;
    side.with_keeper().await;
    let owner = owner(&side).await;
    let administrator = token_with(&side, Permissions::ADMINISTRATOR).await;
    side.begin().await;
    let gone = format!("/discord-import/gone/{}", uuid::Uuid::now_v7());
    for (route, for_owner) in [
        (("GET", "/discord-import"), StatusCode::OK),
        (("POST", BEGIN), StatusCode::CONFLICT),
        (("POST", "/discord-import/code"), StatusCode::OK),
        (("POST", "/discord-import/token"), StatusCode::CONFLICT),
        (("GET", "/discord-import/channels"), StatusCode::CONFLICT),
        (("POST", "/discord-import/start"), StatusCode::CONFLICT),
        (("POST", "/discord-import/pause"), StatusCode::CONFLICT),
        (("POST", "/discord-import/removal"), StatusCode::CONFLICT),
        (("POST", gone.as_str()), StatusCode::CONFLICT),
        (("PUT", "/discord-import/names"), StatusCode::NO_CONTENT),
        (("DELETE", "/discord-import"), StatusCode::OK),
    ] {
        let body = match route.0 {
            "GET" | "DELETE" => Value::Null,
            _ => {
                json!({ "token": TOKEN, "guild_name": "x", "shown": true, "question": 1, "delete": true })
            }
        };
        let (status, _) = ask(&side, &administrator, route, body.clone()).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{route:?}");
        let (status, _) = ask(&side, &owner, route, body).await;
        assert_eq!(status, for_owner, "{route:?}");
    }
    // What is about one person stays with every administrator.
    let nobody = format!("/discord-import/people/{}", uuid::Uuid::now_v7());
    let route = ("DELETE", nobody.as_str());
    let (status, _) = ask(&side, &administrator, route, Value::Null).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
}

#[tokio::test(flavor = "multi_thread")]
async fn the_overview_names_the_copy_that_is_here_and_not_the_newest_try() {
    let spec = Spec {
        messages: 300,
        ..Spec::default()
    };
    let side = Side::new("import-api-copied", spec).await;
    side.with_keeper().await;
    let owner = owner(&side).await;
    let copied = async || {
        let (_, shown) = ask(&side, &owner, ("GET", "/discord-import"), Value::Null).await;
        shown["copied"].clone()
    };
    side.begin().await;
    assert_eq!(copied().await, Value::Null);
    side.agree().await;
    side.start(Options::default()).await;
    side.done().await;
    let first = copied().await;
    let guild = side.fake.world().guild.to_string();
    assert_eq!(first["guild_id"], json!(guild));
    assert_eq!(first["has_people"], json!(true));

    // A second try that never gets an answer.
    let show = async || {
        ask(&side, &owner, ("GET", "/discord-import"), Value::Null)
            .await
            .1
    };
    let finished = show().await["last_copy"].clone();
    assert_eq!(finished["state"], json!("done"));
    side.begin().await;
    side.agree().await;
    assert_eq!(copied().await, first);
    let (status, _) = ask(&side, &owner, ("DELETE", "/discord-import"), Value::Null).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(copied().await, first);
    let shown = show().await;
    assert_eq!(shown["import"]["state"], json!("cancelled"));
    assert_eq!(shown["last_copy"], finished);
    // Nor does one that ended while it still looked for people hide the report.
    for state in ["cancelled", "failed"] {
        side.begin_agreed().await;
        sqlx::query("UPDATE discord_imports SET state = ?, phase = 'people' WHERE state = 'ready'")
            .bind(state)
            .execute(&side.pool)
            .await
            .unwrap();
        let shown = show().await;
        assert_eq!(shown["import"]["state"], json!(state));
        assert_eq!(shown["last_copy"], finished, "{state}");
    }
    let name = json!({ "guild_name": first["guild_name"] });
    let removal = ("POST", "/discord-import/removal");
    let (status, answer) = ask(&side, &owner, removal, name).await;
    assert!(status.is_success(), "{status} {answer}");
    while show().await["removal"]["finished_at"].is_null() {
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    assert_eq!(show().await["last_copy"], Value::Null);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_reader_learns_whether_older_messages_are_still_to_come() {
    let side = Side::new("import-api-history", Spec::default()).await;
    let world = side.fake.world();
    let id_of = |name: &str| world.channels.iter().find(|c| c.name == name).unwrap().id;
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 40);
    side.start(Options::default()).await;
    side.until(|s| s.progress.messages > 200).await;
    let reader = token_with(&side, Permissions::SEND_MESSAGES).await;
    let general = side.id(Kind::Channel, id_of("general")).await;
    let general = format!("/channels/{general}/history-copy");
    let is_copying = async || ask(&side, &reader, ("GET", &general), Value::Null).await;
    let (yes, no) = (
        json!({ "is_copying": true }),
        json!({ "is_copying": false }),
    );
    assert_eq!(is_copying().await, (StatusCode::OK, yes.clone()));
    side.imports().pause(&side.state).await.unwrap();
    assert_eq!(is_copying().await, (StatusCode::OK, yes));
    side.fake.faults().change(|plan| plan.latency_ms = 0);
    side.imports().start(&side.state, None).await.unwrap();
    side.done().await;
    assert_eq!(is_copying().await, (StatusCode::OK, no));
    let hidden = side.id(Kind::Channel, id_of("mods-only")).await;
    let mut refused = Vec::new();
    for channel in [hidden, uuid::Uuid::now_v7()] {
        let path = format!("/channels/{channel}/history-copy");
        refused.push(ask(&side, &reader, ("GET", &path), Value::Null).await);
    }
    assert_eq!(refused[0].0, StatusCode::FORBIDDEN);
    assert_eq!(refused[0], refused[1], "it tells that the channel exists");
}
