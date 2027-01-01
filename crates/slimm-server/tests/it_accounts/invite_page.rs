// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The https invite link: `GET /invite/{code}` renders a landing page for a
//! usable code and one fixed page for everything else.

use axum::http::StatusCode;
use axum::response::Response;
use slimm_server::ids::UserId;
use tower::ServiceExt;

use crate::support;
use support::overwrite_harness::{app, new_store, register};

async fn fetch(router: &axum::Router, uri: &str) -> (StatusCode, String, Response<()>) {
    let request = axum::http::Request::builder()
        .uri(uri)
        .header("host", "chat.example")
        .header("x-forwarded-proto", "https")
        .body(axum::body::Body::empty())
        .unwrap();
    let response = router.clone().oneshot(request).await.unwrap();
    let (parts, body) = response.into_parts();
    let bytes = axum::body::to_bytes(body, usize::MAX).await.unwrap();
    (
        parts.status,
        String::from_utf8(bytes.to_vec()).unwrap(),
        Response::from_parts(parts, ()),
    )
}

#[tokio::test]
async fn usable_code_renders_the_landing_page() {
    let (store, _guard) = new_store("slimm-invite-page").await;
    let (_, admin_id) = register(&store, "root").await;
    let router = app(store.clone());
    let code = store
        .create_invite(UserId(admin_id.parse().unwrap()), None, None, None)
        .await
        .unwrap()
        .code;

    let (status, html, parts) = fetch(&router, &format!("/invite/{}", code.to_uppercase())).await;

    assert_eq!(status, StatusCode::OK);
    assert!(html.contains(&format!(
        "slimm://join?server=https%3A%2F%2Fchat.example&amp;code={code}"
    )));
    assert!(html.contains(&format!(
        "href=\"/app/#/join?server=https%3A%2F%2Fchat.example&amp;code={code}\""
    )));
    assert_eq!(parts.headers()["referrer-policy"], "no-referrer");
    assert_eq!(parts.headers()["cache-control"], "no-store");
    assert_eq!(parts.headers()["vary"], "User-Agent");
    assert!(
        parts.headers()["content-security-policy"]
            .to_str()
            .unwrap()
            .contains("frame-ancestors 'none'")
    );
}

#[tokio::test]
async fn unusable_codes_are_indistinguishable() {
    let (store, _guard) = new_store("slimm-invite-page-bad").await;
    let (_, admin_id) = register(&store, "root").await;
    let router = app(store.clone());
    let admin = UserId(admin_id.parse().unwrap());
    let revoked = store
        .create_invite(admin, None, None, None)
        .await
        .unwrap()
        .code;
    store
        .revoke_invite(&revoked, slimm_server::store::InviteScope::all())
        .await
        .unwrap();

    let (status_a, html_a, _) = fetch(&router, &format!("/invite/{revoked}")).await;
    let (status_b, html_b, _) = fetch(&router, "/invite/neverissued").await;

    assert_eq!(status_a, StatusCode::NOT_FOUND);
    assert_eq!(status_b, StatusCode::NOT_FOUND);
    assert_eq!(html_a, html_b);
    assert!(!html_a.contains("slimm://"));
}

async fn page_for(router: &axum::Router, code: &str, user_agent: &str) -> String {
    let request = axum::http::Request::builder()
        .uri(format!("/invite/{code}"))
        .header("user-agent", user_agent)
        .body(axum::body::Body::empty())
        .unwrap();
    let response = router.clone().oneshot(request).await.unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
        .await
        .unwrap();
    String::from_utf8(bytes.to_vec()).unwrap()
}

#[tokio::test]
async fn the_download_on_the_page_follows_the_visitors_user_agent() {
    let (store, _guard) = new_store("slimm-invite-page-agent").await;
    let (_, admin_id) = register(&store, "root").await;
    let router = app(store.clone());
    let code = store
        .create_invite(UserId(admin_id.parse().unwrap()), None, None, None)
        .await
        .unwrap()
        .code;

    let windows = page_for(
        &router,
        &code,
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/141 Safari/537.36",
    )
    .await;
    assert!(
        windows.contains("href=\"/get/windows\" class=\"own\" aria-label=\"Download for Windows\"")
    );
    assert_eq!(windows.matches("class=\"own\"").count(), 1);

    let iphone = page_for(
        &router,
        &code,
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 \
         Mobile/15E148 Safari/604.1",
    )
    .await;
    assert!(iphone.contains("Get it on the App Store</a>"));
    assert!(!iphone.contains("/get/"));
}
