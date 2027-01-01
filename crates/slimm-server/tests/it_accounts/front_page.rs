// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `GET /`: the page at a Space's bare address, and the 404 that everything
//! but a read of exactly `/` still answers.

use axum::Router;
use axum::body::Body;
use axum::http::{Method, Request, StatusCode, header};
use axum::response::Response;
use slimm_server::http::ClaimToken;
use slimm_server::store::JoinPolicy;
use tower::ServiceExt;

use crate::support;

const TOKEN: &str = "k2P9-owner-link";

async fn ask(router: &Router, method: Method, uri: &str) -> Response {
    let request = Request::builder()
        .method(method)
        .uri(uri)
        .header("host", "chat.example")
        .header("x-forwarded-proto", "https")
        .body(Body::empty())
        .unwrap();
    router.clone().oneshot(request).await.unwrap()
}

async fn text(response: Response) -> String {
    let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
        .await
        .unwrap();
    String::from_utf8_lossy(&bytes).into_owned()
}

#[tokio::test]
async fn a_claimed_space_is_named_and_says_an_invite_is_needed() {
    let (store, _guard) = support::new_store("slimm-front-claimed").await;
    let admin = support::overwrite_harness::register_with_password(&store, "zanzibar").await;
    let router = support::app::router(store.clone());

    let response = ask(&router, Method::GET, "/").await;
    assert_eq!(response.status(), StatusCode::OK);
    let headers = response.headers().clone();
    assert_eq!(headers[header::CONTENT_TYPE], "text/html; charset=utf-8");
    assert_eq!(headers[header::CACHE_CONTROL], "no-store");
    assert_eq!(headers[header::REFERRER_POLICY], "no-referrer");
    assert_eq!(headers[header::VARY], "User-Agent");
    assert!(
        headers[header::CONTENT_SECURITY_POLICY]
            .to_str()
            .unwrap()
            .contains("frame-ancestors 'none'")
    );
    let html = text(response).await;
    assert!(html.contains("You need an invite to join."));
    assert!(html.contains("href=\"/app/\""));
    assert!(html.contains("fetch(\"/app/version.json\""));
    assert!(html.contains("slimm://join?server=https%3A%2F%2Fchat.example\""));
    assert!(
        !html.contains("zanzibar"),
        "no member is named: {}",
        admin.1
    );
    assert!(!html.contains(env!("CARGO_PKG_VERSION")));
    assert!(!html.contains("member"));

    store.set_join_policy(JoinPolicy::Open).await.unwrap();
    let open = text(ask(&router, Method::GET, "/").await).await;
    assert!(!open.contains("invite"));
}

#[tokio::test]
async fn an_unclaimed_space_is_ready_to_be_set_up() {
    let (store, _guard) = support::new_store("slimm-front-unclaimed").await;
    let router = support::app::router(store.clone());

    let html = text(ask(&router, Method::GET, "/").await).await;
    assert!(html.contains("This Space is not set up yet."));
    for hint in ["owner", "owns", "first account"] {
        assert!(!html.contains(hint), "a stranger reads {hint:?}");
    }
    assert!(html.contains("href=\"/app/\""));
    assert!(!html.contains("invite"));

    let router = router.layer(axum::Extension(ClaimToken::new(TOKEN)));
    let html = text(ask(&router, Method::GET, "/").await).await;
    assert!(html.contains("setup link"));
    assert!(!html.contains("href=\"/app/"));
    assert!(!html.contains(TOKEN));
}

#[tokio::test]
async fn head_answers_like_get_without_a_body() {
    let (store, _guard) = support::new_store("slimm-front-head").await;
    let router = support::app::router(store);

    let response = ask(&router, Method::HEAD, "/").await;
    assert_eq!(response.status(), StatusCode::OK);
    assert_eq!(
        response.headers()[header::CONTENT_TYPE],
        "text/html; charset=utf-8"
    );
    assert_eq!(text(response).await, "");
}

#[tokio::test]
async fn only_a_read_of_exactly_the_bare_address_answers() {
    let (store, _guard) = support::new_store("slimm-front-only").await;
    let state = support::app::state(store);
    let router = slimm_server::http::router(state.clone());
    let writes = [Method::POST, Method::PUT, Method::PATCH, Method::DELETE];
    let others = ["//", "/index.html", "/app", "/app/", "/app/version.json"];

    for read_only in [false, true] {
        if read_only {
            state.hub.set_read_only();
        }
        for method in writes.clone().into_iter().chain([Method::OPTIONS]) {
            let response = ask(&router, method.clone(), "/").await;
            assert_eq!(response.status(), StatusCode::NOT_FOUND, "{method}");
            assert_eq!(text(response).await, "", "{method}");
        }
        for uri in others {
            let response = ask(&router, Method::GET, uri).await;
            assert_eq!(response.status(), StatusCode::NOT_FOUND, "{uri}");
            assert_eq!(text(response).await, "", "{uri}");
        }
    }
}

#[tokio::test]
async fn the_picture_shows_only_where_anybody_may_join() {
    let (store, _guard) = support::new_store("slimm-front-icon").await;
    let (token, _) = support::overwrite_harness::register_with_password(&store, "zanzibar").await;
    let router = support::app::router(store.clone());
    store.set_join_policy(JoinPolicy::Open).await.unwrap();

    let none = ask(&router, Method::GET, "/?icon").await;
    assert_eq!(none.status(), StatusCode::NOT_FOUND);
    assert!(
        !text(ask(&router, Method::GET, "/").await)
            .await
            .contains("src=\"/?icon\"")
    );

    let png: &[u8] = b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR\0\0\0\x10\0\0\0\x10\x08\x06\0\0\0\0\0\0\0\0\0\0\0IDAT\0\0\0\0IEND\0\0\0\0";
    let upload = Request::builder()
        .method(Method::POST)
        .uri("/space/icon")
        .header("authorization", format!("Bearer {token}"))
        .header("content-type", "application/octet-stream")
        .body(Body::from(png.to_vec()))
        .unwrap();
    let upload = router.clone().oneshot(upload).await.unwrap();
    assert_eq!(upload.status(), StatusCode::OK);

    assert!(
        text(ask(&router, Method::GET, "/").await)
            .await
            .contains("src=\"/?icon\"")
    );
    let icon = ask(&router, Method::GET, "/?icon").await;
    assert_eq!(icon.status(), StatusCode::OK);
    assert_eq!(icon.headers()[header::CONTENT_TYPE], "image/png");

    store.set_join_policy(JoinPolicy::Invite).await.unwrap();
    let hidden = ask(&router, Method::GET, "/?icon").await;
    assert_eq!(hidden.status(), StatusCode::NOT_FOUND);
    let html = text(ask(&router, Method::GET, "/").await).await;
    assert!(!html.contains("?icon"));
    assert!(html.contains("class=\"icon letter\""));
}
