// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a new account may not do yet, path by path over HTTP, and who is exempt.

use axum::body::Body;
use axum::http::{Request, StatusCode};
use serde_json::{Value, json};
use slimm_server::ids::UserId;
use slimm_server::media::Media;
use tower::ServiceExt;
use uuid::Uuid;

use crate::support;
use support::app::{TestApp, call, json_body_or_null};

mod exemptions;
mod paths;
mod words;

const LINK: &str = "see https://example.com/now";

/// A claimed deployment whose new accounts are limited for a day.
struct Limited {
    app: TestApp,
    general: String,
    _media: support::TestDirGuard,
}

impl Limited {
    async fn start() -> Self {
        let (root, media) = support::TestDirGuard::new("slimm-new-accounts");
        let held = Media::new(&root, 1 << 20).unwrap();
        let app = TestApp::start_with("slimm-new-accounts", |state| state.media(held)).await;
        let general = app.general_channel().await;
        let limited = Self {
            app,
            general,
            _media: media,
        };
        limited.set_limit(86_400).await;
        // Turning the limit on frees whoever is here, and these tests need the two to be new.
        sqlx::query("DELETE FROM new_account_freed")
            .execute(&limited.app.pool)
            .await
            .unwrap();
        limited
    }

    async fn set_limit(&self, seconds: i64) {
        let body = json!({ "new_account_limit_seconds": seconds });
        let (status, body) = self.admin("PATCH", "/space/settings", Some(body)).await;
        assert_eq!(status, StatusCode::OK, "{body}");
    }

    async fn admin(&self, method: &str, uri: &str, body: Option<Value>) -> (StatusCode, Value) {
        self.app
            .call(method, uri, &self.app.admin.token, body)
            .await
    }

    async fn member(&self, method: &str, uri: &str, body: Option<Value>) -> (StatusCode, Value) {
        self.app
            .call(method, uri, &self.app.member.token, body)
            .await
    }

    async fn raw(&self, uri: &str, token: &str) -> (StatusCode, Value) {
        let request = Request::builder()
            .method("POST")
            .uri(uri)
            .header("authorization", format!("Bearer {token}"))
            .header("content-type", "application/octet-stream")
            .body(Body::from(support::images::small_png()))
            .unwrap();
        let response = self.app.router.clone().oneshot(request).await.unwrap();
        let status = response.status();
        (status, json_body_or_null(response).await)
    }

    fn messages(&self) -> String {
        format!("/channels/{}/messages", self.general)
    }

    async fn say(&self, token: &str, content: &str) -> (StatusCode, Value) {
        let body = json!({ "id": Uuid::now_v7(), "content": content });
        call(
            &self.app.router,
            "POST",
            &self.messages(),
            Some(token),
            Some(body),
        )
        .await
    }

    /// Makes the account as old as `seconds`.
    async fn age(&self, user: UserId, seconds: i64) {
        sqlx::query("UPDATE users SET created_at = created_at - ? WHERE id = ?")
            .bind(seconds * 1000)
            .bind(user)
            .execute(&self.app.pool)
            .await
            .unwrap();
    }
}

#[track_caller]
fn refused((status, body): (StatusCode, Value)) {
    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
    assert_eq!(body["code"], "new_account", "{body}");
}

#[track_caller]
fn passed((status, body): (StatusCode, Value)) {
    assert!(status.is_success(), "{status} {body}");
}
