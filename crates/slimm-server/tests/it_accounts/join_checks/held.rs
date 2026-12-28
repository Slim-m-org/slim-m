// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! An account that waits is outside of everything but its own routes, and nobody sees it.

use axum::http::StatusCode;
use serde_json::json;
use slimm_server::hub::Hub;

use super::{From, Person, Space, space};
use crate::support::app;
use crate::support::overwrite_harness::general_channel_id;

async fn held(prefix: &str) -> (Space, Person) {
    let space = space(prefix).await;
    space.checks(json!({"approval": true})).await;
    let robin = space.join("robin", From::default()).await;
    (space, robin)
}

#[tokio::test]
async fn every_other_route_is_closed_with_the_same_word() {
    let (space, robin) = held("held-closed").await;
    let general = general_channel_id(&space.store).await;
    let write = json!({"id": uuid::Uuid::now_v7().to_string(), "content": "hello"});
    let messages = format!("/channels/{general}/messages");
    let dm = format!("/dms/{}", space.owner_id);
    let removal = format!("/members/{}/removal", space.owner_id);
    for (method, route, body) in [
        ("GET", "/members", None),
        ("GET", "/roles", None),
        ("GET", "/emoji", None),
        ("GET", "/members/removed", None),
        ("PUT", removal.as_str(), None),
        ("POST", messages.as_str(), Some(write)),
        ("POST", dm.as_str(), None),
        ("POST", "/invites", Some(json!({}))),
        ("POST", "/auth/ws-ticket", None),
        ("GET", "/join/requests", None),
        ("GET", "/search/messages?q=a", None),
    ] {
        let (status, body) = space.ask(&robin.token, (method, route), body).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{method} {route}: {body}");
        assert_eq!(body["code"], "join_pending", "{method} {route}: {body}");
    }
    let (status, channels) = space.ask(&robin.token, ("GET", "/channels"), None).await;
    assert_eq!((status, channels), (StatusCode::OK, json!([])));
    let (status, _) = space.ask(&robin.token, ("GET", &messages), None).await;
    assert_ne!(status, StatusCode::OK);
}

#[tokio::test]
async fn an_invite_redeemed_while_waiting_skips_nothing() {
    let (space, robin) = held("held-invite").await;
    let invite = space.invite_by(&space.owner).await;
    let route = format!("/invites/{invite}/redeem");
    let (status, _) = space.ask(&robin.token, ("POST", &route), None).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert!(!space.is_in(&robin).await);
}

#[tokio::test]
async fn members_do_not_see_or_reach_somebody_who_waits() {
    let (space, robin) = held("held-unseen").await;
    let (_, members) = space.ask(&space.owner, ("GET", "/members"), None).await;
    assert!(!members.to_string().contains(&robin.id), "{members}");
    let dm = format!("/dms/{}", robin.id);
    let (status, body) = space.ask(&space.owner, ("POST", &dm), None).await;
    assert_eq!(status, StatusCode::NOT_FOUND, "{body}");
    let friend = space.store.create_user("friend", "friend").await.unwrap();
    let group = json!({"user_ids": [robin.id, friend.id.to_string()]});
    let (status, body) = space
        .ask(&space.owner, ("POST", "/dms/groups"), Some(group))
        .await;
    assert_eq!(status, StatusCode::NOT_FOUND, "{body}");
    space.accept(&robin).await;
    let (_, members) = space.ask(&space.owner, ("GET", "/members"), None).await;
    assert!(members.to_string().contains(&robin.id));
}

#[tokio::test]
async fn nobody_else_learns_of_somebody_who_waits() {
    let (mut space, robin) = held("held-quiet").await;
    let member = space.join("member", From::default()).await;
    space.accept(&member).await;
    let hub = Hub::new();
    space.app = app::builder(space.store.clone()).hub(hub.clone()).router();
    let mut events = hub.subscribe();

    let profile = format!("/users/{}", robin.id);
    let listed = format!("/users?ids={}", robin.id);
    let avatar = format!("/users/{}/avatar", robin.id);
    for (token, status) in [
        (&member.token, StatusCode::NOT_FOUND),
        (&space.owner, StatusCode::OK),
    ] {
        assert_eq!(space.ask(token, ("GET", &profile), None).await.0, status);
    }
    let (_, people) = space.ask(&member.token, ("GET", &listed), None).await;
    assert_eq!(people, json!([]));
    let (_, people) = space.ask(&space.owner, ("GET", &listed), None).await;
    assert_eq!(people.as_array().unwrap().len(), 1);
    let (_, body) = space.ask(&member.token, ("GET", &avatar), None).await;
    assert_eq!(body["error"], "user not found", "{body}");

    let nickname = format!("/members/{}/nickname", robin.id);
    let name = Some(json!({"nickname": "Robin"}));
    let (status, why) = space.ask(&space.owner, ("PUT", &nickname), name).await;
    assert!(status.is_success(), "{why}");
    let answer = json!({"ban": false});
    space
        .answer(&space.owner, &robin.id, "decline", Some(answer))
        .await;
    let sam = space.join("sam", From::default()).await;
    let answer = Some(json!({"ban": true}));
    space.answer(&space.owner, &sam.id, "decline", answer).await;
    let mut told = 0;
    while let Ok(event) = events.try_recv() {
        let words = format!("{event:?}");
        let names_one = [&robin.id, &sam.id].iter().any(|id| words.contains(*id));
        let is_theirs = words.contains("Session") || words.contains("AuditLog");
        assert!(!names_one || is_theirs, "{words}");
        told += usize::from(words.contains("JoinRequestsChanged"));
    }
    assert!(told >= 4, "{told}");
}

#[tokio::test]
async fn signing_in_again_or_joining_twice_changes_nothing() {
    let (space, robin) = held("held-again").await;
    let login = json!({"username": "robin", "password": "hunter2hunter2", "device_name": "cli"});
    let (status, body) = space.post_from("/auth/login", None, login).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let again = Person {
        id: robin.id.clone(),
        token: body["access_token"].as_str().unwrap().to_owned(),
    };
    assert_eq!(space.steps(&again).await, json!(["approval"]));
    assert!(!space.is_in(&again).await);
    let second = space.join("robin2", From::default()).await;
    assert_eq!(space.steps(&second).await, json!(["approval"]));
    assert_eq!(
        space.requests().await.len(),
        2,
        "one request for each account"
    );
}

#[tokio::test]
async fn two_registrations_at_once_both_wait() {
    let space = space("held-race").await;
    space.checks(json!({"approval": true})).await;
    let (a, b) = tokio::join!(
        space.join("a", From::default()),
        space.join("b", From::default())
    );
    assert!(!space.is_in(&a).await && !space.is_in(&b).await);
    assert_eq!(space.requests().await.len(), 2);
}

#[tokio::test]
async fn somebody_who_waits_can_leave() {
    let (space, robin) = held("held-leave").await;
    let body = Some(json!({"password": "hunter2hunter2"}));
    let (status, why) = space.ask(&robin.token, ("DELETE", "/account"), body).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{why}");
    assert!(space.requests().await.is_empty());
    assert_eq!(space.count("SELECT COUNT(*) FROM pending_members").await, 0);
}

#[tokio::test]
async fn the_welcome_message_comes_when_somebody_is_let_in() {
    let (space, robin) = held("held-welcome").await;
    let greetings = "SELECT COUNT(*) FROM messages";
    let before = space.count(greetings).await;
    space.accept(&robin).await;
    let after = space.count(greetings).await;
    let sam = space.join("sam", From::default()).await;
    assert_eq!(
        space.count(greetings).await,
        after,
        "nobody is greeted while they wait"
    );
    space.accept(&sam).await;
    assert_eq!(space.count(greetings).await - after, after - before);
}

async fn turn_gate(space: &Space, channel: &str, is_on: bool) {
    let gate = json!({"enabled": is_on, "rules": "be kind", "rules_channel_id": channel,
        "joins_paused": false});
    let route = ("PUT", "/space/join-gate");
    let (status, why) = space.ask(&space.owner, route, Some(gate)).await;
    assert_eq!(status, StatusCode::OK, "{why}");
}

#[tokio::test]
async fn the_rules_channel_is_the_one_that_can_be_read() {
    let (space, robin) = held("held-rules").await;
    let general = general_channel_id(&space.store).await;
    turn_gate(&space, &general, true).await;
    let sam = space.join("sam", From::default()).await;
    let messages = format!("/channels/{general}/messages");
    let (status, _) = space.ask(&sam.token, ("GET", &messages), None).await;
    assert_eq!(status, StatusCode::OK);
    let read = ("GET", messages.as_str());
    turn_gate(&space, &general, false).await;
    let (status, _) = space.ask(&sam.token, read, None).await;
    assert_ne!(status, StatusCode::OK, "a channel left over opens nothing");
    turn_gate(&space, &general, true).await;
    let write = json!({"id": uuid::Uuid::now_v7().to_string(), "content": "hello"});
    let (status, body) = space
        .ask(&sam.token, ("POST", &messages), Some(write))
        .await;
    assert_eq!(
        (status, &body["code"]),
        (StatusCode::FORBIDDEN, &json!("join_pending"))
    );
    assert!(
        !space.is_in(&robin).await,
        "turning the rules on frees nobody"
    );
}
