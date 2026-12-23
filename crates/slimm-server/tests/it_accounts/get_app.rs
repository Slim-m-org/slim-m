// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `GET /get/{system}` through the real router, against a stand-in for GitHub.

use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;

use axum::Router;
use axum::http::{HeaderMap, StatusCode};
use serde_json::json;
use slimm_server::http::get_app::ClientDownloads;
use tower::ServiceExt;

use crate::support;
use support::overwrite_harness::new_store;

const BASE: &str = "https://github.com/Slim-m-org/slim-m/releases";
const FALLBACK: &str = "https://github.com/Slim-m-org/slim-m/releases/latest";

#[derive(Default)]
struct Github {
    asked: AtomicUsize,
    down: std::sync::atomic::AtomicBool,
    headers: std::sync::Mutex<Option<HeaderMap>>,
}

fn setup_url() -> String {
    format!("{BASE}/download/client-v0.158.1/slim-m-setup-0.158.1.exe")
}

async fn stand_in() -> (String, Arc<Github>) {
    let github = Arc::new(Github::default());
    let seen = github.clone();
    let router = Router::new().route(
        "/releases",
        axum::routing::get(move |headers: HeaderMap| async move {
            seen.asked.fetch_add(1, Ordering::SeqCst);
            *seen.headers.lock().unwrap() = Some(headers);
            tokio::time::sleep(Duration::from_millis(100)).await;
            if seen.down.load(Ordering::SeqCst) {
                return (StatusCode::FORBIDDEN, String::new());
            }
            let list = json!([{
                "tag_name": "client-v0.158.1",
                "assets": [{
                    "name": "slim-m-setup-0.158.1.exe",
                    "browser_download_url": setup_url(),
                }],
            }]);
            (StatusCode::OK, list.to_string())
        }),
    );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}/releases", listener.local_addr().unwrap());
    tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });
    (url, github)
}

async fn router(downloads: ClientDownloads) -> (Router, support::TestDbGuard) {
    let (store, guard) = new_store("slimm-get-app").await;
    let router = support::app::builder(store)
        .client_downloads(downloads)
        .router();
    (router, guard)
}

async fn get(router: &Router, system: &str) -> (StatusCode, Option<String>) {
    let request = axum::http::Request::builder()
        .uri(format!("/get/{system}"))
        .header("user-agent", "a-visitor")
        .header("cookie", "secret=1")
        .body(axum::body::Body::empty())
        .unwrap();
    let response = router.clone().oneshot(request).await.unwrap();
    let location = response
        .headers()
        .get("location")
        .map(|value| value.to_str().unwrap().to_owned());
    (response.status(), location)
}

#[tokio::test]
async fn many_visitors_cost_one_request_that_carries_nothing_of_theirs() {
    let (url, github) = stand_in().await;
    let (router, _guard) = router(ClientDownloads::for_test(&url, Duration::from_secs(60))).await;

    let (a, b, c) = tokio::join!(
        get(&router, "windows"),
        get(&router, "windows"),
        get(&router, "windows")
    );
    for answer in [a, b, c, get(&router, "windows").await] {
        assert_eq!(answer, (StatusCode::FOUND, Some(setup_url())));
    }
    assert_eq!(github.asked.load(Ordering::SeqCst), 1);

    let sent = github.headers.lock().unwrap().clone().unwrap();
    assert!(sent.get("cookie").is_none());
    assert!(sent.get("x-forwarded-for").is_none());
    assert!(sent["user-agent"].to_str().unwrap().starts_with("slimm-"));
}

#[tokio::test]
async fn github_down_answers_the_last_known_address() {
    let (url, github) = stand_in().await;
    let (router, _guard) = router(ClientDownloads::for_test(&url, Duration::ZERO)).await;
    assert_eq!(get(&router, "windows").await.1, Some(setup_url()));

    github.down.store(true, Ordering::SeqCst);

    assert_eq!(get(&router, "windows").await.1, Some(setup_url()));
    assert_eq!(github.asked.load(Ordering::SeqCst), 2);
}

#[tokio::test]
async fn github_down_from_the_start_answers_the_latest_release_and_is_not_asked_again() {
    let (url, github) = stand_in().await;
    github.down.store(true, Ordering::SeqCst);
    let (router, _guard) = router(ClientDownloads::for_test(&url, Duration::from_secs(60))).await;

    for system in ["windows", "linux"] {
        assert_eq!(
            get(&router, system).await,
            (StatusCode::FOUND, Some(FALLBACK.to_owned()))
        );
    }
    assert_eq!(github.asked.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn an_unknown_system_is_not_found() {
    let (router, _guard) = router(ClientDownloads::disabled()).await;
    for system in ["ios", "freebsd"] {
        assert_eq!(get(&router, system).await, (StatusCode::NOT_FOUND, None));
    }
}
