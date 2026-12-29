// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The setting itself, and everybody the limits are not for.

use axum::http::StatusCode;
use serde_json::json;
use slimm_server::permissions::Permissions;

use super::{LINK, Limited, passed, refused};
use crate::support;
use support::app::TestApp;

#[tokio::test]
async fn the_default_follows_who_may_join() {
    let t = TestApp::start("slimm-new-account-default").await;
    let read = async || {
        let (_, body) = t.call("GET", "/space/settings", &t.admin.token, None).await;
        body["new_account_limit_seconds"].as_i64().unwrap()
    };
    assert_eq!(read().await, 0, "invite only starts off");
    let open = json!({ "join_policy": "open" });
    passed(
        t.call("PATCH", "/space/settings", &t.admin.token, Some(open))
            .await,
    );
    assert_eq!(read().await, 86_400, "open starts at one day");
    let off = json!({ "new_account_limit_seconds": 0 });
    passed(
        t.call("PATCH", "/space/settings", &t.admin.token, Some(off))
            .await,
    );
    assert_eq!(read().await, 0, "a choice outlasts the default");
}

#[tokio::test]
async fn only_the_offered_lengths_are_taken() {
    let t = Limited::start().await;
    for seconds in [-1, 60, 7200, 2_592_000] {
        let body = json!({ "new_account_limit_seconds": seconds });
        let (status, _) = t.admin("PATCH", "/space/settings", Some(body)).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{seconds}");
    }
    for seconds in [0, 3600, 86_400, 259_200, 604_800] {
        t.set_limit(seconds).await;
    }
}

#[tokio::test]
async fn the_limits_end_by_the_servers_clock() {
    let t = Limited::start().await;
    let (_, me) = t.member("GET", "/me", None).await;
    assert!(me["new_account_seconds_left"].as_i64().unwrap() > 86_000);
    t.age(t.app.member.id, 86_401).await;
    passed(t.say(&t.app.member.token, LINK).await);
    let (_, me) = t.member("GET", "/me", None).await;
    assert!(me["new_account_seconds_left"].is_null());
}

#[tokio::test]
async fn a_moderator_frees_one_person_and_a_member_cannot() {
    let t = Limited::start().await;
    let uri = format!("/members/{}/new-account", t.app.member.id);
    let (status, _) = t.member("DELETE", &uri, None).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    let (_, state) = t.admin("GET", &uri, None).await;
    assert!(state["seconds_left"].as_i64().is_some());
    passed(t.admin("DELETE", &uri, None).await);
    passed(t.admin("DELETE", &uri, None).await);
    let (_, state) = t.admin("GET", &uri, None).await;
    assert!(state["seconds_left"].is_null());
    passed(t.say(&t.app.member.token, LINK).await);
}

#[tokio::test]
async fn a_role_given_by_hand_counts_as_trust() {
    let t = Limited::start().await;
    let role = t.app.create_role("Regular", 0).await;
    let uri = format!("/members/{}/roles/{role}", t.app.member.id);
    passed(t.admin("PUT", &uri, None).await);
    passed(t.say(&t.app.member.token, LINK).await);
    passed(t.admin("DELETE", &uri, None).await);
    refused(t.say(&t.app.member.token, LINK).await);
}

#[tokio::test]
async fn a_moderating_permission_exempts() {
    let t = Limited::start().await;
    let held = Permissions::MANAGE_MESSAGES.bits();
    let role = t.app.create_role("Mods", held).await;
    sqlx::query(
        "INSERT INTO member_roles (user_id, role_id) \
         SELECT ?, id FROM roles WHERE name = 'Mods'",
    )
    .bind(t.app.member.id)
    .execute(&t.app.pool)
    .await
    .unwrap();
    assert!(!role.is_empty());
    passed(t.say(&t.app.member.token, LINK).await);
}

#[tokio::test]
async fn naming_the_moderators_is_not_a_mass_mention() {
    let t = Limited::start().await;
    let mods = t
        .app
        .create_role("Mods", Permissions::MANAGE_MESSAGES.bits())
        .await;
    let crowd = t.app.create_role("Crowd", 0).await;
    for role in [&mods, &crowd] {
        let body = json!({ "mentionable": true });
        passed(
            t.admin("PATCH", &format!("/roles/{role}"), Some(body))
                .await,
        );
    }
    passed(t.say(&t.app.member.token, "help @[Mods]").await);
    refused(t.say(&t.app.member.token, "hi @[Crowd]").await);
    refused(t.say(&t.app.member.token, "@[Mods] @everyone").await);
}

#[tokio::test]
async fn a_bot_is_never_limited() {
    let t = Limited::start().await;
    let (status, bot) = t
        .admin(
            "POST",
            "/bots",
            Some(json!({ "username": "helper", "permissions": 6 })),
        )
        .await;
    assert!(status.is_success(), "{bot}");
    passed(t.say(bot["token"].as_str().unwrap(), LINK).await);
}
