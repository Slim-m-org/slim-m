// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The host gets the owner of a Space back in: a code, unless one of their devices says no.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::hub::Event;
use slimm_server::permissions::Permissions;
use tokio::sync::broadcast::error::TryRecvError;

use crate::support;
use support::app::{call, register_account};
use support::made_up_host::{GATE_KEY, Hosted, hosted, hosts_word};

const RESET: (&str, &str) = ("POST", "/hosted/owner-reset");
const STEP_OFF: (&str, &str) = ("POST", "/hosted/second-step-off");
const HOUR_MS: i64 = 60 * 60 * 1000;
const DAY_MS: i64 = 24 * HOUR_MS;

async fn reset(space: &Hosted) -> Value {
    let who = json!({ "owner": space.owner.id.to_string() });
    let (status, said) = space.host_asks(Some(&hosts_word()), RESET, who).await;
    assert_eq!(status, StatusCode::OK, "{said}");
    said
}

/// As if everything so far had happened `earlier` ms before it did.
async fn time_passes(space: &Hosted, earlier: i64) {
    for sql in [
        "UPDATE host_owner_reset SET asked_at = asked_at - ?1, open_from = open_from - ?1, answered_at = answered_at - ?1",
        "UPDATE refresh_tokens SET issued_at = issued_at - ?1",
    ] {
        let done = sqlx::query(sql).bind(earlier).execute(&space.pool);
        done.await.unwrap();
    }
}

async fn no_device_in_use(space: &Hosted) {
    time_passes(space, 8 * DAY_MS).await;
}

async fn question(space: &Hosted) -> Value {
    let (_, shown) = space.ask(("GET", "/host"), Value::Null).await;
    shown["reset"].clone()
}

async fn answers(space: &Hosted, is_me: bool) -> StatusCode {
    let body = json!({ "is_me": is_me });
    space.ask(("POST", "/host/reset"), body).await.0
}

async fn log_actions(space: &Hosted) -> Vec<(String, bool)> {
    let sql =
        "SELECT action, actor_id IS NULL FROM moderation_audit_log ORDER BY created_at, rowid";
    let lines = sqlx::query_as(sql).fetch_all(&space.pool);
    lines.await.unwrap()
}

#[tokio::test]
async fn only_the_word_of_the_host_counts_on_the_line() {
    let space = hosted("host-reset-key").await;
    let who = json!({ "owner": space.owner.id.to_string() });
    for route in [
        RESET,
        STEP_OFF,
        ("GET", "/hosted/move"),
        ("DELETE", "/hosted/move"),
        ("POST", "/hosted/move/pause"),
        ("POST", "/hosted/move/invite"),
    ] {
        let body = if route.0 == "GET" {
            Value::Null
        } else {
            who.clone()
        };
        // Each comes with the key of a server that is not on the line.
        for word in [None, Some(GATE_KEY), Some("made-up")] {
            let (status, _) = space.host_asks(word, route, body.clone()).await;
            assert_eq!(status, StatusCode::UNAUTHORIZED, "{route:?} {word:?}");
        }
        let token = Some(space.owner.token.as_str());
        let (status, _) = call(&space.app, route.0, route.1, token, None).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED, "{route:?} as the owner");
    }
    let (status, _) = space
        .host_asks(Some(&hosts_word()), ("GET", "/hosted/move"), Value::Null)
        .await;
    assert_eq!(status, StatusCode::OK);
}

#[tokio::test]
async fn without_a_device_in_use_the_owner_gets_a_code_that_signs_everybody_out() {
    let space = hosted("host-reset-code").await;
    let step = crate::totp_support::enrol_and_confirm(&space.app, &space.owner.token).await;
    no_device_in_use(&space).await;
    let said = reset(&space).await;
    assert_eq!(
        (&said["state"], &said["username"]),
        (&json!("code"), &json!("maya"))
    );
    let last = log_actions(&space).await.pop().unwrap();
    assert_eq!(last, ("host_reset_code".to_owned(), true));

    let spend = json!({ "code": said["code"], "new_password": "another-good-one" });
    let (status, said) = call(&space.app, "POST", "/auth/reset", None, Some(spend)).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{said}");
    let (status, _) = space.ask(("GET", "/me"), Value::Null).await;
    assert_eq!(
        status,
        StatusCode::UNAUTHORIZED,
        "every device is signed out"
    );
    let login = json!({ "username": "maya", "password": "another-good-one", "device_name": "new" });
    let (status, said) = call(&space.app, "POST", "/auth/login", None, Some(login)).await;
    assert_eq!(
        status,
        StatusCode::ACCEPTED,
        "the second step stays: {said}"
    );
    assert!(!step.1.is_empty());
}

#[tokio::test]
async fn a_device_in_use_is_asked_first_and_silence_opens_it_a_day_later() {
    let space = hosted("host-reset-waits").await;
    let mut news = space.hub.subscribe();
    let said = reset(&space).await;
    assert_eq!(said["state"], "waits", "{said}");
    let event = news.try_recv().unwrap();
    assert!(matches!(event, Event::HostChanged { user_id } if user_id == space.owner.id));
    let shown = question(&space).await;
    assert_eq!(shown["open_at"], said["open_at"]);
    let wait = shown["open_at"].as_i64().unwrap() - shown["asked_at"].as_i64().unwrap();
    assert_eq!(wait, DAY_MS);

    // Asked again it is the same question, and the devices hear nothing new.
    assert_eq!(reset(&space).await, said);
    assert!(matches!(news.try_recv(), Err(TryRecvError::Empty)));
    time_passes(&space, 23 * HOUR_MS).await;
    assert_eq!(reset(&space).await["state"], "waits");
    time_passes(&space, 2 * HOUR_MS).await;
    let code = reset(&space).await;
    assert_eq!(code["state"], "code");

    let spend = json!({ "code": code["code"], "new_password": "another-good-one" });
    call(&space.app, "POST", "/auth/reset", None, Some(spend)).await;
    let left: i64 = sqlx::query_scalar("SELECT count(*) FROM host_owner_reset")
        .fetch_one(&space.pool)
        .await
        .unwrap();
    assert_eq!(left, 0, "the question ended with the new password");
}

#[tokio::test]
async fn a_no_stops_it_for_a_week_and_ends_a_code_already_out() {
    let space = hosted("host-reset-no").await;
    assert_eq!(answers(&space, false).await, StatusCode::CONFLICT);
    reset(&space).await;
    time_passes(&space, 25 * HOUR_MS).await;
    let out = reset(&space).await;
    assert_eq!(out["state"], "code");
    assert_eq!(answers(&space, false).await, StatusCode::NO_CONTENT);
    assert_eq!(question(&space).await, Value::Null);
    let spend = json!({ "code": out["code"], "new_password": "another-good-one" });
    let (status, _) = call(&space.app, "POST", "/auth/reset", None, Some(spend)).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);

    let stopped = reset(&space).await;
    assert_eq!(stopped["state"], "stopped");
    time_passes(&space, 6 * DAY_MS).await;
    assert_eq!(reset(&space).await["state"], "stopped");
    assert_eq!(
        answers(&space, true).await,
        StatusCode::CONFLICT,
        "a no stands"
    );
    time_passes(&space, 2 * DAY_MS).await;
    assert_eq!(reset(&space).await["state"], "code");
}

#[tokio::test]
async fn a_yes_opens_it_at_once() {
    let space = hosted("host-reset-yes").await;
    reset(&space).await;
    assert_eq!(answers(&space, true).await, StatusCode::NO_CONTENT);
    assert_eq!(answers(&space, true).await, StatusCode::CONFLICT);
    assert_eq!(reset(&space).await["state"], "code");
}

#[tokio::test]
async fn asked_twice_at_once_it_is_one_question() {
    let space = hosted("host-reset-twice").await;
    let mut news = space.hub.subscribe();
    let (first, second) = tokio::join!(reset(&space), reset(&space));
    assert_eq!(first["state"], "waits");
    assert_eq!(first, second);
    assert!(news.try_recv().is_ok());
    assert!(news.try_recv().is_err());
}

#[tokio::test]
async fn it_is_for_the_owner_of_this_moment_alone() {
    let space = hosted("host-reset-others").await;
    let ada = register_account(&space.store, "ada").await;
    let word = hosts_word();
    let bot = space
        .store
        .create_bot("helper", "Helper", Permissions::NONE, space.owner.id)
        .await;
    let bot = bot.unwrap().bot.user_id;
    for id in [ada.id.to_string(), bot.to_string()] {
        let who = json!({ "owner": id });
        let (_, said) = space.host_asks(Some(&word), RESET, who.clone()).await;
        assert_eq!(said, json!({ "state": "not_owner" }));
        let (status, _) = space.host_asks(Some(&word), STEP_OFF, who).await;
        assert_eq!(status, StatusCode::CONFLICT);
    }
    let who = json!({ "owner": "nobody" });
    let (status, _) = space.host_asks(Some(&word), RESET, who).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);

    // Handed on while the question waits: the one before gets no code from it.
    reset(&space).await;
    sqlx::query("UPDATE space_settings SET owner_id = ?")
        .bind(ada.id)
        .execute(&space.pool)
        .await
        .unwrap();
    assert_eq!(reset(&space).await, json!({ "state": "not_owner" }));
    let who = json!({ "owner": ada.id.to_string() });
    let (_, said) = space.host_asks(Some(&word), RESET, who).await;
    assert_eq!(said["state"], "waits", "their own device is asked");
}

#[tokio::test]
async fn the_second_step_goes_off_and_the_devices_say_so() {
    let space = hosted("host-reset-step").await;
    let who = json!({ "owner": space.owner.id.to_string() });
    let word = hosts_word();
    let (status, _) = space.host_asks(Some(&word), STEP_OFF, who.clone()).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "off already");
    assert!(log_actions(&space).await.is_empty());

    crate::totp_support::enrol_and_confirm(&space.app, &space.owner.token).await;
    let mut news = space.hub.subscribe();
    let (status, _) = space.host_asks(Some(&word), STEP_OFF, who).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert!(matches!(news.try_recv(), Ok(Event::HostChanged { .. })));
    let last = log_actions(&space).await.pop().unwrap();
    assert_eq!(last, ("host_second_step_off".to_owned(), true));
    let (_, factor) = space.ask(("GET", "/auth/totp"), Value::Null).await;
    assert_eq!(factor["enabled"], false);
    let (_, shown) = space.ask(("GET", "/host"), Value::Null).await;
    assert_eq!(shown["notes"], json!(["second_step_off"]));

    crate::totp_support::enrol_and_confirm(&space.app, &space.owner.token).await;
    let (_, shown) = space.ask(("GET", "/host"), Value::Null).await;
    assert_eq!(shown["notes"], json!([]));
}
