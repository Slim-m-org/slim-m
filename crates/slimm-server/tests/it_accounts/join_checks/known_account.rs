// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! In a copied Space new people link the account they had there, or wait for approval.

use axum::http::StatusCode;
use axum::{Extension, Router};
use serde_json::{Value, json};
use slimm_server::http::portal_link::PortalLinks;

use super::{From, Person, Space, space};
use crate::portal_link::{ANN, HERE};
use crate::support::app::{self, call_as};
use crate::support::discord_link::{complete_at, handoff_in, text_body};
use crate::support::portal::{self, Running, agree, agree_at_slack};

const BEN: (&str, &str) = ("T0HARBOUR", "U0BEN");

/// A Space with people copied into it, that offers links through the real portal.
pub(super) async fn copied(prefix: &str, people: &[&str]) -> (Space, Running) {
    let running = portal::run().await;
    let mut space = space(prefix).await;
    let links = PortalLinks::at(&running.at, HERE).unwrap();
    links.look().await;
    space.app = app::app(space.store.clone()).layer(Extension(links));
    for (n, person) in people.iter().enumerate() {
        add_person(&space, n, person.parse().unwrap()).await;
    }
    (space, running)
}

async fn add_person(space: &Space, n: usize, snowflake: i64) {
    let name = format!("copied{n}");
    let user = space.store.create_user(&name, &name).await.unwrap();
    sqlx::query("UPDATE users SET is_webhook = 1 WHERE id = ?")
        .bind(user.id)
        .execute(&space.pool)
        .await
        .unwrap();
    sqlx::query("INSERT INTO imported_people (user_id, snowflake, display_name) VALUES (?, ?, ?)")
        .bind(user.id)
        .bind(snowflake)
        .bind(&name)
        .execute(&space.pool)
        .await
        .unwrap();
}

pub(super) async fn link(space: &Space, token: &str, service: &str) -> StatusCode {
    let route = format!("/me/links/{service}/start");
    let (status, body) = call_as(&space.app, "POST", &route, token, None).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let start = body["url"].as_str().unwrap();
    let landed = match service {
        "slack" => agree_at_slack(start, BEN).await,
        // The made-up Discord takes each code once, and the name is part of it.
        _ => agree(start, (ANN.0, &uuid::Uuid::now_v7().simple().to_string())).await,
    };
    let page = arrive(&space.app, &landed).await;
    complete_at(service, &space.app, token, &handoff_in(&page))
        .await
        .status()
}

async fn arrive(app: &Router, at: &url::Url) -> String {
    let request = axum::http::Request::post("/links/portal/callback")
        .header("content-type", "application/x-www-form-urlencoded")
        .header("origin", "null")
        .body(axum::body::Body::from(at.query().unwrap().to_owned()))
        .unwrap();
    let page = tower::ServiceExt::oneshot(app.clone(), request)
        .await
        .unwrap();
    assert_eq!(page.status(), StatusCode::OK);
    text_body(page).await
}

pub(super) async fn claimed_by(space: &Space, person: &Person) -> i64 {
    sqlx::query_scalar("SELECT COUNT(*) FROM imported_people_claims WHERE user_id = ?")
        .bind(uuid::Uuid::parse_str(&person.id).unwrap())
        .fetch_one(&space.pool)
        .await
        .unwrap()
}

#[tokio::test]
async fn somebody_from_the_old_place_is_in_once_they_linked() {
    let (space, _running) = copied("known-in", &[ANN.0]).await;
    let body = space.checks(json!({"known_account": true})).await;
    assert_eq!(body["known_account_available"], true);
    let robin = space.join("robin", From::default()).await;
    let status = space.status(&robin).await;
    assert_eq!(status["steps"], json!(["link"]));
    assert_eq!(
        status["link"],
        json!({"providers": ["discord", "slack"], "not_found": false})
    );
    assert_eq!(space.reasons(&robin).await, json!(["link"]));

    assert_eq!(link(&space, &robin.token, "discord").await, StatusCode::OK);
    assert!(space.is_in(&robin).await);
    assert_eq!(
        claimed_by(&space, &robin).await,
        1,
        "and gets their old messages"
    );
}

#[tokio::test]
async fn somebody_who_was_not_there_waits_for_approval() {
    let (space, _running) = copied("known-out", &["42"]).await;
    space.checks(json!({"known_account": true})).await;
    let robin = space.join("robin", From::default()).await;
    assert_eq!(link(&space, &robin.token, "discord").await, StatusCode::OK);
    let status = space.status(&robin).await;
    assert_eq!(status["steps"], json!(["link", "approval"]));
    assert_eq!(status["link"]["not_found"], true);
    assert_eq!(space.reasons(&robin).await, json!(["not_found"]));
    assert!(!space.is_in(&robin).await);
    space.accept(&robin).await;
    assert!(space.is_in(&robin).await);
}

#[tokio::test]
async fn a_slack_account_from_the_old_place_counts_as_well() {
    let (space, _running) = copied("known-slack", &["42"]).await;
    assert_eq!(link(&space, &space.owner, "slack").await, StatusCode::OK);
    let linked: String = sqlx::query_scalar("SELECT external_id FROM linked_accounts")
        .fetch_one(&space.pool)
        .await
        .unwrap();
    let (workspace, person) = linked.split_once(':').unwrap();
    let unlink = ("DELETE", "/me/links/slack");
    space.ask(&space.owner, unlink, None::<Value>).await;
    add_person(&space, 9, person.parse().unwrap()).await;
    sqlx::query("UPDATE imported_people SET origin = 'slack', workspace = ? WHERE snowflake != 42")
        .bind(workspace.parse::<i64>().unwrap())
        .execute(&space.pool)
        .await
        .unwrap();
    space.checks(json!({"known_account": true})).await;
    let robin = space.join("robin", From::default()).await;
    assert_eq!(link(&space, &robin.token, "slack").await, StatusCode::OK);
    assert!(space.is_in(&robin).await);
}

#[tokio::test]
async fn somebody_banned_in_the_old_place_waits_for_approval() {
    let (space, _running) = copied("known-banned", &[ANN.0]).await;
    sqlx::query("UPDATE imported_people SET is_banned = 1")
        .execute(&space.pool)
        .await
        .unwrap();
    space.checks(json!({"known_account": true})).await;
    let robin = space.join("robin", From::default()).await;
    link(&space, &robin.token, "discord").await;
    assert!(!space.is_in(&robin).await);
}

#[tokio::test]
async fn nobody_becomes_a_copied_person_before_they_are_in() {
    let (space, _running) = copied("known-held", &[ANN.0]).await;
    space
        .checks(json!({"known_account": true, "approval": true}))
        .await;
    let robin = space.join("robin", From::default()).await;
    link(&space, &robin.token, "discord").await;
    assert_eq!(space.steps(&robin).await, json!(["approval"]));
    assert_eq!(claimed_by(&space, &robin).await, 0);
    space.accept(&robin).await;
    assert_eq!(claimed_by(&space, &robin).await, 1);
}

#[tokio::test]
async fn one_account_of_the_old_place_lets_in_one_person() {
    let (space, _running) = copied("known-once", &[ANN.0]).await;
    space
        .checks(json!({"known_account": true, "approval": true}))
        .await;
    let first = space.join("first", From::default()).await;
    let second = space.join("second", From::default()).await;
    let unlink = ("DELETE", "/me/links/discord");
    link(&space, &first.token, "discord").await;
    assert_eq!(space.steps(&first).await, json!(["approval"]));
    space.ask(&first.token, unlink, None).await;
    assert_eq!(
        space.steps(&first).await,
        json!(["link", "approval"]),
        "without the link its step is open again"
    );
    link(&space, &second.token, "discord").await;
    assert_eq!(space.steps(&second).await, json!(["approval"]));

    space.checks(json!({"approval": false})).await;
    assert!(space.is_in(&second).await);
    assert!(!space.is_in(&first).await);
    space.ask(&second.token, unlink, None).await;
    link(&space, &first.token, "discord").await;
    assert_eq!(space.status(&first).await["link"]["not_found"], true);
    assert!(!space.is_in(&first).await, "it has let somebody in already");
}

/// The link is looked at again when the last other step ends, whatever took it away.
#[tokio::test]
async fn a_link_that_is_gone_by_the_time_somebody_is_let_in_counts_for_nothing() {
    let (space, _running) = copied("known-gone", &[ANN.0]).await;
    space
        .checks(json!({"known_account": true, "approval": true}))
        .await;
    let robin = space.join("robin", From::default()).await;
    link(&space, &robin.token, "discord").await;
    sqlx::query("DELETE FROM linked_accounts")
        .execute(&space.pool)
        .await
        .unwrap();
    space.checks(json!({"approval": false})).await;
    assert_eq!(space.steps(&robin).await, json!(["link"]));
    assert!(!space.is_in(&robin).await);
}

#[tokio::test]
async fn turning_somebody_down_leaves_the_copied_person_to_the_real_one() {
    let (space, _running) = copied("known-decline", &[ANN.0]).await;
    space
        .checks(json!({"known_account": true, "approval": true}))
        .await;
    let thief = space.join("thief", From::default()).await;
    link(&space, &thief.token, "discord").await;
    let status = space
        .answer(&space.owner, &thief.id, "decline", Some(json!({})))
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert_eq!(space.count("SELECT COUNT(*) FROM imported_people").await, 1);
    assert_eq!(
        space
            .count("SELECT COUNT(*) FROM imported_people_blocked")
            .await,
        0
    );

    let ann = space.join("ann", From::default()).await;
    assert_eq!(link(&space, &ann.token, "discord").await, StatusCode::OK);
    space.accept(&ann).await;
    assert_eq!(claimed_by(&space, &ann).await, 1);
}

/// Whom the Space lists as removed, as id, name and whether the account is gone.
async fn removed(space: &Space) -> Vec<(String, String, bool)> {
    let (status, all) = space
        .ask(&space.owner, ("GET", "/members/removed"), None)
        .await;
    assert_eq!(status, StatusCode::OK, "{all}");
    let rows = all.as_array().unwrap().iter();
    rows.map(|row| {
        let text = |field: &str| row[field].as_str().unwrap().to_owned();
        let is_gone = row["account_deleted"].as_bool().unwrap();
        (text("user_id"), text("username"), is_gone)
    })
    .collect()
}

#[tokio::test]
async fn a_ban_on_somebody_who_waited_outlives_their_account_until_it_is_lifted() {
    let (space, _running) = copied("known-ban-stays", &[ANN.0]).await;
    let checks = json!({"known_account": true, "approval": true, "returning": "auto"});
    space.checks(checks).await;
    let from = From {
        address: Some("8.8.4.4"),
        install: Some("install-robin"),
        invite: None,
    };
    let robin = space.join("robin", from).await;
    assert_eq!(link(&space, &robin.token, "discord").await, StatusCode::OK);
    assert_eq!(space.steps(&robin).await, json!(["approval"]));
    space.ban(&robin).await;
    let listed = |name: &str, is_gone| vec![(robin.id.clone(), name.to_owned(), is_gone)];
    assert_eq!(removed(&space).await, listed("robin", false));
    let delete = format!("/members/{}/account", robin.id);
    let (status, why) = space.ask(&space.owner, ("DELETE", &delete), None).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{why}");
    assert_eq!(removed(&space).await, listed("copied0", true));

    let second = space.join("second", From::default()).await;
    link(&space, &second.token, "discord").await;
    assert_eq!(space.status(&second).await["link"]["not_found"], true);
    let unlink = ("DELETE", "/me/links/discord");
    space.ask(&second.token, unlink, None).await;

    let lift = format!("/members/{}/removal", robin.id);
    let (status, why) = space.ask(&space.owner, ("DELETE", &lift), None).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{why}");
    assert_eq!(removed(&space).await, []);
    let marks = "SELECT COUNT(*) FROM join_marks WHERE banned_at IS NOT NULL";
    assert_eq!(space.count(marks).await, 0);
    link(&space, &second.token, "discord").await;
    assert_eq!(space.steps(&second).await, json!(["approval"]));
    space.accept(&second).await;
    assert_eq!(claimed_by(&space, &second).await, 1);
}
