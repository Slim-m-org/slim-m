// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What goes on being deleted after somebody was removed, and what ends it.

use std::time::Duration;

use axum::http::StatusCode;
use serde_json::json;
use uuid::Uuid;

use super::support::app::{TestApp, register_id};
use slimm_server::ids::UserId;

struct Space {
    app: TestApp,
    general: String,
}

impl Space {
    async fn start(name: &str) -> Self {
        let app = TestApp::start(name).await;
        let general = app.general_channel().await;
        Self { app, general }
    }

    /// Somebody new who has written this much.
    async fn spammer(&self, name: &str, wrote: i64) -> UserId {
        let who = register_id(&self.app.store, name).await;
        let many = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?1)
            INSERT INTO messages (id, channel_id, author_id, seq, content, is_encrypted, created_at)
            SELECT randomblob(16), ?2, ?3, i + (SELECT COALESCE(MAX(seq), 0) FROM messages), 'spam',
                   0, CAST(unixepoch('subsec') * 1000 AS INTEGER) - 1000 FROM n";
        let query = sqlx::query(many).bind(wrote);
        let query = query
            .bind(Uuid::parse_str(&self.general).unwrap())
            .bind(who);
        query.execute(&self.app.pool).await.unwrap();
        who
    }

    async fn ban(&self, who: UserId, token: &str) {
        let path = format!("/members/{who}/removal");
        let how = json!({"delete_messages_seconds": 3600});
        let (status, said) = self.app.call("PUT", &path, token, Some(how)).await;
        assert_eq!(status, StatusCode::NO_CONTENT, "{said}");
    }

    async fn left(&self, who: UserId) -> i64 {
        let left = "SELECT COUNT(*) FROM messages WHERE author_id = ? AND deleted_at IS NULL";
        let left = sqlx::query_scalar(left).bind(who);
        left.fetch_one(&self.app.pool).await.unwrap()
    }

    /// What stays once nothing is deleted any more.
    async fn stays(&self, who: UserId) -> i64 {
        let mut left = self.left(who).await;
        loop {
            tokio::time::sleep(Duration::from_secs(2)).await;
            let now = self.left(who).await;
            if now == left {
                return now;
            }
            left = now;
        }
    }
}

#[tokio::test]
async fn letting_somebody_back_in_ends_it() {
    let space = Space::start("clear-lifted").await;
    let who = space.spammer("many", 3_000).await;
    let admin = &space.app.admin.token;
    space.ban(who, admin).await;
    let path = format!("/members/{who}/removal");
    let (status, _) = space.app.call("DELETE", &path, admin, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert!(space.stays(who).await > 1_000);
}

#[tokio::test]
async fn a_moderator_who_may_not_ban_any_more_deletes_no_more() {
    let space = Space::start("clear-demoted").await;
    let who = space.spammer("many", 3_000).await;
    let app = &space.app;
    let role = Uuid::now_v7().to_string();
    let bits = slimm_server::permissions::Permissions::BAN_MEMBERS.bits();
    let body = json!({"id": role, "name": "moderator", "permissions": bits});
    let admin = &app.admin.token;
    let (status, said) = app.call("POST", "/roles", admin, Some(body)).await;
    assert!(status.is_success(), "{said}");
    let path = format!("/members/{}/roles/{role}", app.member.id);
    let give = async |method: &str| {
        let (status, said) = app.call(method, &path, admin, None).await;
        assert!(status.is_success(), "{said}");
    };
    give("PUT").await;
    space.ban(who, &app.member.token).await;
    give("DELETE").await;
    assert!(space.stays(who).await > 1_000);
}

#[tokio::test]
async fn a_moderator_who_is_out_deletes_no_more() {
    let space = Space::start("clear-moderator-out").await;
    let who = space.spammer("many", 3_000).await;
    let app = &space.app;
    space.ban(who, &app.admin.token).await;
    // Nobody can remove the only administrator, so this is written past the routes.
    let out = "INSERT INTO space_removals (user_id, removed_at, may_return) VALUES (?, 0, 0)";
    let out = sqlx::query(out).bind(app.admin.id);
    out.execute(&app.pool).await.unwrap();
    assert!(space.stays(who).await > 1_000);
}

#[tokio::test]
async fn a_large_clean_up_does_not_hold_up_a_small_one() {
    let space = Space::start("clear-turns").await;
    let large = space.spammer("large", 6_000).await;
    let small = space.spammer("small", 1_200).await;
    for who in [large, small] {
        space.ban(who, &space.app.admin.token).await;
    }
    let gone = async {
        while space.left(small).await > 0 {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    };
    let within = Duration::from_secs(60);
    tokio::time::timeout(within, gone).await.unwrap();
    assert!(space.left(large).await > 1_000, "it had to wait");
}
