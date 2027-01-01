// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the owner of a hosted Space has their host do, against a made-up one.

use std::time::Duration;

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::permissions::Permissions;

use crate::support;
use support::app::{call, register_account};
use support::made_up_host::{Hosted, PASSWORD, RESET_PAGE, hosted, state};

/// Every route, with a body that would do.
fn routes() -> Vec<((&'static str, &'static str), Value)> {
    vec![
        (("GET", "/host"), Value::Null),
        (("POST", "/host/page"), json!({ "password": PASSWORD })),
        (("POST", "/host/trip"), json!({ "for": "bring" })),
        (("POST", "/host/server"), json!({ "guild": "5000" })),
        (("DELETE", "/host/server"), Value::Null),
        (("POST", "/host/ask"), Value::Null),
        (("DELETE", "/host/ask"), Value::Null),
        (("POST", "/host/start"), json!({ "files": "all" })),
        (
            ("POST", "/host/me"),
            json!({ "is_me": true, "password": PASSWORD }),
        ),
        (("DELETE", "/host/me"), json!({ "password": PASSWORD })),
        (("POST", "/host/look"), Value::Null),
        (("POST", "/host/reset"), json!({ "is_me": true })),
    ]
}

#[tokio::test]
async fn without_a_host_none_of_it_is_there() {
    let (store, _guard) = support::new_store("host-line-none").await;
    let ada = register_account(&store, "ada").await;
    let app = support::app::router(store);
    for ((method, path), body) in routes() {
        let body = (!body.is_null()).then_some(body);
        let (status, said) = call(&app, method, path, Some(&ada.token), body).await;
        assert_eq!(status, StatusCode::NOT_FOUND, "{method} {path} {said}");
    }
    let who = json!({ "owner": ada.id.to_string() });
    for path in ["/hosted/owner-reset", "/hosted/second-step-off"] {
        let (status, _) = call(&app, "POST", path, None, Some(who.clone())).await;
        assert_eq!(status, StatusCode::NOT_FOUND, "{path}");
    }
    let (_, version) = call(&app, "GET", "/version", None, None).await;
    assert!(version.get("owner_reset_url").is_none(), "{version}");
}

#[tokio::test]
async fn only_the_owner_reaches_it() {
    let space = hosted("host-line-rights").await;
    let member = register_account(&space.store, "ada").await;
    let admin = register_account(&space.store, "grace").await;
    let role = space
        .store
        .create_role("Admin", Permissions::ALL, false)
        .await
        .unwrap();
    space.store.assign_role(admin.id, role).await.unwrap();
    for ((method, path), body) in routes() {
        let body = (!body.is_null()).then_some(body);
        for (who, token, wanted) in [
            ("a member", Some(&member.token), StatusCode::FORBIDDEN),
            ("an admin", Some(&admin.token), StatusCode::FORBIDDEN),
            ("nobody", None, StatusCode::UNAUTHORIZED),
        ] {
            let token = token.map(String::as_str);
            let (status, said) = call(&space.app, method, path, token, body.clone()).await;
            assert_eq!(status, wanted, "{who}: {method} {path} {said}");
        }
    }
    assert!(space.host.asked().is_empty());
}

#[tokio::test]
async fn the_owner_sees_what_the_host_says_and_nothing_about_a_person() {
    let space = hosted("host-line-state").await;
    let states = support::made_up_host::examples()["states"].clone();
    for example in states.as_object().unwrap().keys() {
        let mut said = state(example);
        said["person"] = json!({ "id": "80351110224678912", "username": "maya_at_discord" });
        space.host.says("state", StatusCode::OK, said.to_string());
        let (status, shown) = space.ask(("GET", "/host"), Value::Null).await;
        assert_eq!(status, StatusCode::OK);
        let mut wanted = state(example);
        wanted["reset"] = Value::Null;
        wanted["is_away"] = json!(false);
        assert_eq!(shown, wanted, "{example}");
    }
    let (_, version) = call(&space.app, "GET", "/version", None, None).await;
    assert_eq!(version["owner_reset_url"], RESET_PAGE);
}

#[tokio::test]
async fn a_host_that_does_not_answer_is_away_and_the_rest_stays() {
    let space = hosted("host-line-away").await;
    let huge = format!("{{\"notes\":[\"{}\"]}}", "a".repeat(600 * 1024));
    let bad_address = json!({ "ask": { "url": "javascript:alert(1)", "until": 1 } });
    for (status, body) in [
        (StatusCode::OK, huge),
        (StatusCode::OK, "<html>".to_owned()),
        (StatusCode::OK, "[]".to_owned()),
        (StatusCode::OK, bad_address.to_string()),
        (StatusCode::UNAUTHORIZED, "{}".to_owned()),
        (StatusCode::NOT_FOUND, "{}".to_owned()),
        (StatusCode::FOUND, String::new()),
        (StatusCode::INTERNAL_SERVER_ERROR, "{}".to_owned()),
    ] {
        space.host.says("state", status, body.clone());
        space.host.says("look", status, body);
        let (code, said) = space.ask(("GET", "/host"), Value::Null).await;
        assert_eq!((code, &said["is_away"]), (StatusCode::OK, &json!(true)));
        assert!(said["bot"].is_null() && said["move"].is_null(), "{said}");
        let (code, said) = space.ask(("POST", "/host/look"), Value::Null).await;
        assert_eq!(code, StatusCode::SERVICE_UNAVAILABLE, "{status}");
        assert_eq!(said["code"], "host_away");
    }
}

#[tokio::test]
async fn a_slow_host_does_not_hold_the_owner() {
    let space = hosted("host-line-slow").await;
    space.host.takes(Duration::from_secs(60));
    let asked = space.ask(("GET", "/host"), Value::Null);
    let answer = tokio::time::timeout(Duration::from_secs(20), asked).await;
    let (_, said) = answer.expect("the server gave up on the host");
    assert_eq!(said["is_away"], true);
}

#[tokio::test]
async fn a_refusal_comes_through_with_its_word() {
    let space = hosted("host-line-refusals").await;
    let words = [
        ("taken", "taken"),
        ("needs_owner", "needs_owner"),
        ("closed", "closed"),
        ("a_new_word", "not_now"),
    ];
    for (word, shown) in words {
        let refusal = json!({ "error": "the host's own words", "code": word });
        let conflict = StatusCode::CONFLICT;
        space.host.says("server", conflict, refusal.to_string());
        let guild = json!({ "guild": "5000" });
        let (status, said) = space.ask(("POST", "/host/server"), guild).await;
        assert_eq!((status, &said["code"]), (conflict, &json!(shown)));
        assert!(!said.to_string().contains("own words"), "{said}");
    }
    space.host.says("look", StatusCode::TOO_MANY_REQUESTS, "{}");
    let (status, said) = space.ask(("POST", "/host/look"), Value::Null).await;
    assert_eq!(status, StatusCode::TOO_MANY_REQUESTS);
    assert_eq!(said["code"], "too_often");
}

async fn asks(
    space: &Hosted,
    route: (&str, &str),
    body: Value,
) -> (StatusCode, Vec<(String, Value)>) {
    let (status, _) = space.ask(route, body).await;
    let mut asked = space.host.asked();
    for (_, body) in &mut asked {
        let owner = body.as_object_mut().unwrap().remove("owner");
        assert_eq!(owner, Some(json!(space.owner.id.to_string())));
    }
    (status, asked)
}

#[tokio::test]
async fn each_wish_reaches_the_host_in_its_own_words() {
    let space = hosted("host-line-wishes").await;
    for (route, body, what, wanted) in [
        (
            ("POST", "/host/trip"),
            json!({ "for": "bring" }),
            "trip",
            json!({ "for": "bring" }),
        ),
        (
            ("POST", "/host/trip"),
            json!({ "for": "post", "text": " We moved. " }),
            "trip",
            json!({ "for": "post", "text": "We moved." }),
        ),
        (
            ("POST", "/host/server"),
            json!({ "guild": "5000" }),
            "server",
            json!({ "guild": "5000" }),
        ),
        (("DELETE", "/host/server"), Value::Null, "let-go", json!({})),
        (
            ("POST", "/host/ask"),
            Value::Null,
            "ask",
            json!({ "is_on": true, "name": "Maya" }),
        ),
        (
            ("DELETE", "/host/ask"),
            Value::Null,
            "ask",
            json!({ "is_on": false, "name": "" }),
        ),
        (
            ("POST", "/host/start"),
            json!({ "files": "newest" }),
            "start",
            json!({ "files": "newest" }),
        ),
        (
            ("POST", "/host/start"),
            json!({ "files": "all", "optimize_files": true }),
            "start",
            json!({ "files": "all", "optimize_files": true }),
        ),
        (
            ("POST", "/host/start"),
            json!({ "files": "all", "optimize_files": false }),
            "start",
            json!({ "files": "all" }),
        ),
        (("POST", "/host/look"), Value::Null, "look", json!({})),
    ] {
        let (status, asked) = asks(&space, route, body).await;
        assert_eq!(status, StatusCode::OK, "{route:?}");
        assert_eq!(asked, [(what.to_owned(), wanted)], "{route:?}");
    }
    for (route, body) in [
        (("POST", "/host/trip"), json!({ "for": "somewhere" })),
        (("POST", "/host/trip"), json!({ "for": "post" })),
        (
            ("POST", "/host/trip"),
            json!({ "for": "post", "text": "a".repeat(2001) }),
        ),
        (("POST", "/host/server"), json!({ "guild": "chess" })),
        (("POST", "/host/start"), json!({ "files": "some" })),
    ] {
        let (status, asked) = asks(&space, route, body).await;
        assert!(status.is_client_error(), "{route:?} {status}");
        assert!(asked.is_empty(), "{route:?}");
    }
}

#[tokio::test]
async fn the_page_about_the_plan_takes_the_password_and_the_second_step() {
    let space = hosted("host-line-page").await;
    let page = ("POST", "/host/page");
    for (body, refused) in [
        (json!({}), StatusCode::BAD_REQUEST),
        (json!({ "password": "wrong" }), StatusCode::FORBIDDEN),
    ] {
        let (status, asked) = asks(&space, page, body).await;
        assert_eq!((status, asked.len()), (refused, 0));
    }
    let password = json!({ "password": PASSWORD });
    let (status, asked) = asks(&space, page, password.clone()).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(asked, [("page".to_owned(), json!({ "name": "Maya" }))]);

    crate::totp_support::enrol_and_confirm(&space.app, &space.owner.token).await;
    let (status, asked) = asks(&space, page, password).await;
    assert!(status.is_client_error(), "{status}");
    assert!(asked.is_empty());
}

#[tokio::test]
async fn a_yes_links_the_account_and_a_way_back_is_not_replaced_without_the_password() {
    let space = hosted("host-line-me").await;
    let mut said = state("counted");
    said["person"] = json!({
        "id": "80351110224678912", "username": "maya_h", "global_name": "Maya", "avatar": null
    });
    space.host.says("me", StatusCode::OK, said.to_string());
    let links = ("GET", "/me/links");
    let me = ("POST", "/host/me");

    let (status, asked) = asks(&space, me, json!({ "is_me": false })).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(asked, [("me".to_owned(), json!({ "is_me": false }))]);
    assert_eq!(space.ask(links, Value::Null).await.1, json!([]));

    let shown_one = json!({ "is_me": true, "which": "one" });
    let (status, asked) = asks(&space, me, shown_one.clone()).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(asked.last(), Some(&("me".to_owned(), shown_one)));
    let (status, shown) = space.ask(me, json!({ "is_me": true })).await;
    assert_eq!(status, StatusCode::OK, "{shown}");
    assert!(!shown.to_string().contains("maya_h"), "{shown}");
    assert_eq!(
        space.ask(links, Value::Null).await.1[0]["username"],
        "maya_h"
    );

    space.host.is("copying");
    space.host.asked();
    let (status, asked) = asks(&space, me, json!({ "is_me": true })).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(asked, [("state".to_owned(), json!({}))]);
    let body = json!({ "is_me": true, "password": PASSWORD });
    assert_eq!(asks(&space, me, body).await.0, StatusCode::OK);

    let (status, asked) = asks(&space, ("DELETE", "/host/me"), json!({ "password": "no" })).await;
    assert_eq!((status, asked.len()), (StatusCode::FORBIDDEN, 0));
    let password = json!({ "password": PASSWORD });
    let (status, asked) = asks(&space, ("DELETE", "/host/me"), password).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(asked, [("forget".to_owned(), json!({}))]);
}

#[tokio::test]
async fn an_account_that_somebody_else_here_linked_is_refused() {
    let space = hosted("host-line-me-taken").await;
    let ada = register_account(&space.store, "ada").await;
    sqlx::query(
        "INSERT INTO linked_accounts (user_id, provider, external_id, username, linked_at)
         VALUES (?, 'discord', '80351110224678912', 'maya_h', 1)",
    )
    .bind(ada.id)
    .execute(&space.pool)
    .await
    .unwrap();
    let mut said = state("counted");
    said["person"] = json!({
        "id": "80351110224678912", "username": "maya_h", "global_name": null, "avatar": null
    });
    space.host.says("me", StatusCode::OK, said.to_string());
    let (status, _) = space
        .ask(("POST", "/host/me"), json!({ "is_me": true }))
        .await;
    assert_eq!(status, StatusCode::CONFLICT);
}
