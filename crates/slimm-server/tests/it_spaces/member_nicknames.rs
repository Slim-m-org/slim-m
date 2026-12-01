// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Decision 0055: an administrator can give another member or bot a
//! space-local display name that every reader sees, without touching the
//! account's own name.

use axum::Router;
use axum::http::StatusCode;
use serde_json::{Value, json};
use tower::ServiceExt;

use crate::support;
use support::overwrite_harness::{app, new_store, register, request};

struct World {
    router: Router,
    admin: (String, String),
    member: (String, String),
    other: (String, String),
    _guard: support::TestDbGuard,
}

async fn world() -> World {
    let (store, guard) = new_store("slimm-member-nicknames").await;
    let admin = register(&store, "root").await;
    let member = register(&store, "nia").await;
    let other = register(&store, "omar").await;
    World {
        router: app(store),
        admin,
        member,
        other,
        _guard: guard,
    }
}

impl World {
    async fn call(
        &self,
        method: &str,
        uri: &str,
        token: &str,
        body: Option<Value>,
    ) -> (StatusCode, Value) {
        let response = self
            .router
            .clone()
            .oneshot(request(method, uri, Some(token), body))
            .await
            .unwrap();
        let status = response.status();
        let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
            .await
            .unwrap();
        (
            status,
            serde_json::from_slice(&bytes).unwrap_or(Value::Null),
        )
    }

    async fn rename(&self, who: &str, nickname: &str) -> (StatusCode, Value) {
        self.call(
            "PUT",
            &format!("/members/{who}/nickname"),
            &self.admin.0,
            Some(json!({ "nickname": nickname })),
        )
        .await
    }
}

#[tokio::test]
async fn an_admin_renames_a_member_and_every_reader_sees_it() {
    let w = world().await;
    let (status, _) = w.rename(&w.member.1, "Nia the Great").await;
    assert_eq!(status, StatusCode::NO_CONTENT);

    let (_, profile) = w
        .call("GET", &format!("/users/{}", w.member.1), &w.other.0, None)
        .await;
    assert_eq!(profile["display_name"], "Nia the Great");
    assert_eq!(profile["nickname"], "Nia the Great");
    assert_eq!(profile["account_display_name"], "nia");

    let (_, members) = w.call("GET", "/members", &w.other.0, None).await;
    let listed = members
        .as_array()
        .unwrap()
        .iter()
        .find(|m| m["id"] == w.member.1.as_str())
        .cloned()
        .unwrap();
    assert_eq!(listed["display_name"], "Nia the Great");
}

#[tokio::test]
async fn the_account_keeps_its_own_name_in_its_own_session() {
    let w = world().await;
    w.rename(&w.member.1, "Renamed").await;
    let (_, me) = w.call("GET", "/me", &w.member.0, None).await;
    assert_eq!(me["display_name"], "nia");
}

#[tokio::test]
async fn clearing_restores_the_account_name() {
    let w = world().await;
    w.rename(&w.member.1, "Renamed").await;
    let (status, _) = w
        .call(
            "DELETE",
            &format!("/members/{}/nickname", w.member.1),
            &w.admin.0,
            None,
        )
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    let (_, profile) = w
        .call("GET", &format!("/users/{}", w.member.1), &w.other.0, None)
        .await;
    assert_eq!(profile["display_name"], "nia");
    assert!(profile["nickname"].is_null());
}

#[tokio::test]
async fn an_ordinary_member_cannot_rename_anyone() {
    let w = world().await;
    let (status, _) = w
        .call(
            "PUT",
            &format!("/members/{}/nickname", w.other.1),
            &w.member.0,
            Some(json!({ "nickname": "Nope" })),
        )
        .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn hidden_blank_and_overlong_names_are_refused() {
    let w = world().await;
    for bad in ["", "   ", "a\u{202E}b", "a\u{200B}b", &"x".repeat(65)] {
        let (status, _) = w.rename(&w.member.1, bad).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{bad:?}");
    }
}

#[tokio::test]
async fn a_bot_can_be_renamed_too() {
    let w = world().await;
    let (_, bot) = w
        .call(
            "POST",
            "/bots",
            &w.admin.0,
            Some(json!({ "username": "tuner", "display_name": "Tuner" })),
        )
        .await;
    let bot_id = bot["bot"]["user_id"]
        .as_str()
        .or_else(|| bot["user_id"].as_str())
        .unwrap()
        .to_owned();
    let (status, _) = w.rename(&bot_id, "House DJ").await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    let (_, profile) = w
        .call("GET", &format!("/users/{bot_id}"), &w.other.0, None)
        .await;
    assert_eq!(profile["display_name"], "House DJ");
}

#[tokio::test]
async fn renames_and_clears_are_in_the_audit_log() {
    let w = world().await;
    w.rename(&w.member.1, "Renamed").await;
    w.call(
        "DELETE",
        &format!("/members/{}/nickname", w.member.1),
        &w.admin.0,
        None,
    )
    .await;
    let (_, history) = w
        .call("GET", "/reports/history?limit=60", &w.admin.0, None)
        .await;
    let actions: Vec<&str> = history
        .as_array()
        .unwrap()
        .iter()
        .filter_map(|e| e["action"].as_str())
        .collect();
    assert!(actions.contains(&"nickname_set"), "{actions:?}");
    assert!(actions.contains(&"nickname_clear"), "{actions:?}");
}

#[tokio::test]
async fn an_admin_cannot_rename_a_more_powerful_account() {
    let w = world().await;
    let (status, _) = w
        .call(
            "PUT",
            &format!("/members/{}/nickname", w.admin.1),
            &w.member.0,
            Some(json!({ "nickname": "Boss" })),
        )
        .await;
    assert_ne!(status, StatusCode::NO_CONTENT);
}

#[tokio::test]
async fn a_direct_message_list_shows_the_nickname() {
    let w = world().await;
    w.call("POST", &format!("/dms/{}", w.member.1), &w.other.0, None)
        .await;
    w.rename(&w.member.1, "Renamed").await;
    let (_, dms) = w.call("GET", "/dms", &w.other.0, None).await;
    assert_eq!(dms[0]["user"]["display_name"], "Renamed");
}

impl World {
    async fn as_member(
        &self,
        method: &str,
        uri: &str,
        who: &(String, String),
        body: Option<Value>,
    ) -> (StatusCode, Value) {
        self.call(method, uri, &who.0, body).await
    }

    async fn profile_name(&self, who: &str) -> Value {
        let (_, profile) = self
            .call("GET", &format!("/users/{who}"), &self.admin.0, None)
            .await;
        profile["display_name"].clone()
    }

    async fn everyone_without_change_nickname(&self) {
        let (_, roles) = self.call("GET", "/roles", &self.admin.0, None).await;
        let everyone = roles
            .as_array()
            .unwrap()
            .iter()
            .find(|r| r["is_everyone"] == json!(true))
            .unwrap()
            .clone();
        let held = everyone["permissions"].as_i64().unwrap();
        let without = held & !slimm_server::permissions::Permissions::CHANGE_NICKNAME.bits();
        let (status, _) = self
            .call(
                "PATCH",
                &format!("/roles/{}", everyone["id"].as_str().unwrap()),
                &self.admin.0,
                Some(json!({ "permissions": without })),
            )
            .await;
        assert_eq!(status, StatusCode::OK);
    }
}

#[tokio::test]
async fn a_member_sets_and_clears_their_own_nickname_by_default() {
    let w = world().await;
    let (status, _) = w
        .as_member(
            "PUT",
            "/me/nickname",
            &w.member,
            Some(json!({ "nickname": "  Nia of the Hill " })),
        )
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert_eq!(w.profile_name(&w.member.1).await, "Nia of the Hill");

    let (status, _) = w.as_member("DELETE", "/me/nickname", &w.member, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert_eq!(w.profile_name(&w.member.1).await, "nia");
}

#[tokio::test]
async fn the_member_route_accepts_the_callers_own_id_under_the_same_rule() {
    let w = world().await;
    let uri = format!("/members/{}/nickname", w.member.1);
    let (status, _) = w
        .as_member("PUT", &uri, &w.member, Some(json!({ "nickname": "Mine" })))
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert_eq!(w.profile_name(&w.member.1).await, "Mine");
    let (status, _) = w.as_member("DELETE", &uri, &w.member, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert_eq!(w.profile_name(&w.member.1).await, "nia");
}

#[tokio::test]
async fn without_change_nickname_a_member_cannot_name_themselves() {
    let w = world().await;
    w.everyone_without_change_nickname().await;
    let own = format!("/members/{}/nickname", w.member.1);
    for (method, uri, body) in [
        ("PUT", "/me/nickname", Some(json!({ "nickname": "Nope" }))),
        ("DELETE", "/me/nickname", None),
        ("PUT", own.as_str(), Some(json!({ "nickname": "Nope" }))),
        ("DELETE", own.as_str(), None),
    ] {
        let (status, _) = w.as_member(method, uri, &w.member, body).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{method} {uri}");
    }
    assert_eq!(w.profile_name(&w.member.1).await, "nia");
}

#[tokio::test]
async fn an_administrator_still_names_themselves_without_the_everyone_bit() {
    let w = world().await;
    w.everyone_without_change_nickname().await;
    let (status, _) = w
        .as_member(
            "PUT",
            "/me/nickname",
            &w.admin,
            Some(json!({ "nickname": "Root" })),
        )
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
}

#[tokio::test]
async fn naming_someone_else_still_needs_kick_members_not_change_nickname() {
    let w = world().await;
    let uri = format!("/members/{}/nickname", w.other.1);
    let (status, _) = w
        .as_member("PUT", &uri, &w.member, Some(json!({ "nickname": "Nope" })))
        .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    let (status, _) = w.as_member("DELETE", &uri, &w.member, None).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn own_nickname_changes_are_validated_like_any_other() {
    let w = world().await;
    for bad in ["", "   ", "a\u{202E}b", &"x".repeat(65)] {
        let (status, _) = w
            .as_member(
                "PUT",
                "/me/nickname",
                &w.member,
                Some(json!({ "nickname": bad })),
            )
            .await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{bad:?}");
    }
}

#[tokio::test]
async fn a_self_rename_is_not_a_moderation_act() {
    let w = world().await;
    w.as_member(
        "PUT",
        "/me/nickname",
        &w.member,
        Some(json!({ "nickname": "Mine" })),
    )
    .await;
    w.as_member("DELETE", "/me/nickname", &w.member, None).await;
    let (_, history) = w
        .call("GET", "/reports/history?limit=60", &w.admin.0, None)
        .await;
    let nickname_rows = history
        .as_array()
        .unwrap()
        .iter()
        .filter(|e| {
            e["action"]
                .as_str()
                .is_some_and(|a| a.starts_with("nickname"))
        })
        .count();
    assert_eq!(nickname_rows, 0);
}
