// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A kick over the API: out at once, without a role, and back at the next sign-in. And what a
//! removal can take along of what somebody wrote.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::permissions::Permissions;
use uuid::Uuid;

use super::support::app::{TestApp, call};

const PASSWORD: &str = "long enough 1";

/// Somebody with a password, so that they can come back.
struct Guest {
    id: String,
    token: String,
}

async fn register(app: &TestApp) -> Guest {
    let (_, invite) = app
        .call("POST", "/invites", &app.admin.token, Some(json!({})))
        .await;
    let body = json!({"username": "guest", "display_name": "Guest", "password": PASSWORD,
        "device_name": "t", "invite_code": invite["code"]});
    let (status, joined) = call(&app.router, "POST", "/auth/register", None, Some(body)).await;
    assert!(status.is_success(), "{joined}");
    Guest {
        id: joined["user_id"].as_str().unwrap().to_owned(),
        token: joined["access_token"].as_str().unwrap().to_owned(),
    }
}

async fn sign_in(app: &TestApp) -> StatusCode {
    let body = json!({"username": "guest", "password": PASSWORD, "device_name": "t"});
    call(&app.router, "POST", "/auth/login", None, Some(body))
        .await
        .0
}

async fn put_out(app: &TestApp, token: &str, id: &str, how: Value) -> StatusCode {
    let path = format!("/members/{id}/removal");
    app.call("PUT", &path, token, Some(how)).await.0
}

async fn is_listed(app: &TestApp, id: &str) -> bool {
    let (_, list) = app.call("GET", "/members", &app.admin.token, None).await;
    list.as_array().unwrap().iter().any(|one| one["id"] == *id)
}

#[tokio::test]
async fn a_kick_lasts_until_the_next_sign_in_and_takes_the_roles() {
    let app = TestApp::start("kick").await;
    let guest = register(&app).await;
    let role = app.create_role("Regular", 0).await;
    let give = format!("/members/{}/roles/{role}", guest.id);
    app.call("PUT", &give, &app.admin.token, None).await;

    let kick = json!({"may_return": true, "reason": "cool off"});
    let kicked = put_out(&app, &app.admin.token, &guest.id, kick.clone()).await;
    assert_eq!(kicked, StatusCode::NO_CONTENT);
    let (status, _) = app.call("GET", "/me", &guest.token, None).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert!(!is_listed(&app, &guest.id).await);
    let (_, out) = app
        .call("GET", "/members/removed", &app.admin.token, None)
        .await;
    assert_eq!(
        (&out[0]["may_return"], &out[0]["reason"]),
        (&json!(true), &json!("cool off"))
    );

    assert_eq!(sign_in(&app).await, StatusCode::OK);
    assert!(is_listed(&app, &guest.id).await);
    let (_, roles) = app.call("GET", "/roles", &app.admin.token, None).await;
    let held = roles
        .as_array()
        .unwrap()
        .iter()
        .find(|one| one["id"] == *role);
    assert_eq!(held.unwrap()["member_count"], 0);
}

#[tokio::test]
async fn a_kick_never_softens_a_removal_and_a_removal_hardens_a_kick() {
    let app = TestApp::start("kick-ban").await;
    let guest = register(&app).await;
    let (kick, ban) = (json!({"may_return": true}), json!({}));
    let admin = &app.admin.token;
    assert_eq!(
        put_out(&app, admin, &guest.id, kick.clone()).await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        put_out(&app, admin, &guest.id, ban).await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        put_out(&app, admin, &guest.id, kick).await,
        StatusCode::NOT_FOUND
    );
    assert_eq!(sign_in(&app).await, StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn while_nobody_may_join_a_kicked_member_stays_out() {
    let app = TestApp::start("kick-raid").await;
    let guest = register(&app).await;
    let admin = &app.admin.token;
    put_out(&app, admin, &guest.id, json!({"may_return": true})).await;
    let mut gate = app.store.join_gate().await.unwrap();
    gate.joins_paused = true;
    app.store.set_join_gate(&gate).await.unwrap();
    assert_eq!(sign_in(&app).await, StatusCode::FORBIDDEN);
    gate.joins_paused = false;
    app.store.set_join_gate(&gate).await.unwrap();
    assert_eq!(sign_in(&app).await, StatusCode::OK);
}

#[tokio::test]
async fn kicking_needs_only_the_right_to_kick() {
    let app = TestApp::start("kick-right").await;
    let guest = register(&app).await;
    let role = app
        .create_role("Bouncer", Permissions::KICK_MEMBERS.bits())
        .await;
    let give = format!("/members/{}/roles/{role}", app.member.id);
    app.call("PUT", &give, &app.admin.token, None).await;
    let bouncer = &app.member.token;
    assert_eq!(
        put_out(&app, bouncer, &guest.id, json!({})).await,
        StatusCode::FORBIDDEN
    );
    let kick = json!({"may_return": true});
    assert_eq!(
        put_out(&app, bouncer, &guest.id, kick).await,
        StatusCode::NO_CONTENT
    );
}

#[tokio::test]
async fn a_removal_takes_along_what_was_just_written_but_not_in_private() {
    let app = TestApp::start("kick-sweep").await;
    let guest = register(&app).await;
    let (_, dm) = app
        .call(
            "POST",
            &format!("/dms/{}", app.member.id),
            &guest.token,
            Some(json!({})),
        )
        .await;
    let public = [
        app.general_channel().await,
        app.create_channel("other").await,
    ];
    let private = dm["channel_id"].as_str().unwrap().to_owned();
    for channel in public.iter().chain([&private]) {
        let path = format!("/channels/{channel}/messages");
        for text in ["one", "two"] {
            let body = json!({"id": Uuid::now_v7(), "content": text});
            let (status, said) = app.call("POST", &path, &guest.token, Some(body)).await;
            assert!(status.is_success(), "{said}");
        }
    }
    let how = json!({"delete_messages_seconds": 3600});
    put_out(&app, &app.admin.token, &guest.id, how).await;
    let count = async |channel: &str, token: &str| {
        let path = format!("/channels/{channel}/messages");
        let (_, list) = app.call("GET", &path, token, None).await;
        list["messages"]
            .as_array()
            .or(list.as_array())
            .unwrap()
            .len()
    };
    for channel in &public {
        assert_eq!(count(channel, &app.admin.token).await, 0);
    }
    assert_eq!(count(&private, &app.member.token).await, 2);

    let too_far = json!({"delete_messages_seconds": 604_801});
    let refused = put_out(&app, &app.admin.token, &guest.id, too_far).await;
    assert_eq!(refused, StatusCode::BAD_REQUEST);
}

/// Kick Members alone puts somebody out and leaves what they wrote, one by one and in bulk.
#[tokio::test]
async fn a_kick_deletes_nothing_without_the_right_to_ban() {
    let app = TestApp::start("kick-reach").await;
    let guest = register(&app).await;
    let general = app.general_channel().await;
    let path = format!("/channels/{general}/messages");
    let body = json!({"id": Uuid::now_v7(), "content": "x"});
    app.call("POST", &path, &guest.token, Some(body)).await;
    let mods = app
        .create_role("Mods", Permissions::KICK_MEMBERS.bits())
        .await;
    let give = format!("/members/{}/roles/{mods}", app.member.id);
    app.call("PUT", &give, &app.admin.token, None).await;

    let moderator = &app.member.token;
    let how = json!({"may_return": true, "delete_messages_seconds": 60});
    let refused = put_out(&app, moderator, &guest.id, how).await;
    assert_eq!(refused, StatusCode::FORBIDDEN);
    let mut many = json!({"user_ids": [guest.id], "may_return": true,
        "delete_messages_seconds": 60});
    let bulk = async |body: &Value| {
        app.call(
            "POST",
            "/members/bulk-removal",
            moderator,
            Some(body.clone()),
        )
        .await
        .0
    };
    assert_eq!(bulk(&many).await, StatusCode::FORBIDDEN);
    assert!(is_listed(&app, &guest.id).await, "refused as a whole");

    many["delete_messages_seconds"] = json!(0);
    assert_eq!(bulk(&many).await, StatusCode::NO_CONTENT);
    let left: i64 = sqlx::query_scalar("SELECT count(*) FROM messages WHERE deleted_at IS NULL")
        .fetch_one(&app.pool)
        .await
        .unwrap();
    assert_eq!(left, 1);
}

/// More than goes at once, of two people together. Who has come back keeps what they write then.
#[tokio::test]
async fn a_bulk_removal_deletes_the_rest_after_its_answer() {
    let app = TestApp::start("kick-many").await;
    let guest = register(&app).await;
    let general = app.general_channel().await;
    let ids = [app.member.id.to_string(), guest.id.clone()];
    for (from, who) in [10_000, 20_000].into_iter().zip(&ids) {
        let many = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 900)
            INSERT INTO messages (id, channel_id, author_id, seq, content, is_encrypted, created_at)
            SELECT randomblob(16), ?, ?, ? + i, 'spam', 0,
                   CAST(unixepoch('subsec') * 1000 AS INTEGER) - 1000 FROM n";
        let query = sqlx::query(many).bind(Uuid::parse_str(&general).unwrap());
        let query = query.bind(Uuid::parse_str(who).unwrap()).bind(from);
        query.execute(&app.pool).await.unwrap();
    }
    let how = json!({"user_ids": ids, "may_return": true, "delete_messages_seconds": 3600});
    let (status, _) = app
        .call("POST", "/members/bulk-removal", &app.admin.token, Some(how))
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    let left = async |text: &str| -> i64 {
        let left = "SELECT COUNT(*) FROM messages WHERE content = ? AND deleted_at IS NULL";
        let left = sqlx::query_scalar(left).bind(text).fetch_one(&app.pool);
        left.await.unwrap()
    };
    assert!(
        left("spam").await > 0,
        "all of it was deleted before the answer"
    );

    let body = json!({"username": "guest", "password": PASSWORD, "device_name": "t"});
    let (_, back) = call(&app.router, "POST", "/auth/login", None, Some(body)).await;
    let path = format!("/channels/{general}/messages");
    let body = json!({"id": Uuid::now_v7(), "content": "sorry"});
    let token = back["access_token"].as_str().unwrap();
    let (status, said) = app.call("POST", &path, token, Some(body)).await;
    assert!(status.is_success(), "{said}");
    let gone = async {
        while left("spam").await > 0 {
            tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        }
    };
    let within = std::time::Duration::from_secs(60);
    tokio::time::timeout(within, gone)
        .await
        .expect("the rest stayed");
    assert_eq!(left("sorry").await, 1);
}
