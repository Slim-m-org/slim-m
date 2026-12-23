// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `GET /get/{system}` through the real router, against a stand-in for GitHub.

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::time::Duration;

use axum::Router;
use axum::http::{HeaderMap, StatusCode};
use serde_json::json;
use slimm_server::http::get_app::ClientDownloads;
use tower::ServiceExt;

use crate::support;
use support::overwrite_harness::new_store;

const BASE: &str = "https://github.com/Slim-m-org/slim-m/releases";
const FALLBACK: &str = "https://github.com/Slim-m-org/slim-m/releases";

#[derive(Default)]
struct Github {
    asked: AtomicUsize,
    down: AtomicBool,
    server_releases_only: AtomicBool,
    newer: AtomicBool,
    delay_ms: AtomicU64,
    headers: std::sync::Mutex<Option<HeaderMap>>,
}

fn setup_url_of(version: &str) -> String {
    format!("{BASE}/download/client-v{version}/slim-m-setup-{version}.exe")
}

fn setup_url() -> String {
    setup_url_of("0.158.1")
}

fn release_list(github: &Github) -> serde_json::Value {
    if github.server_releases_only.load(Ordering::SeqCst) {
        return json!([{ "tag_name": "server-v0.128.0", "assets": [] }]);
    }
    let version = if github.newer.load(Ordering::SeqCst) {
        "0.159.0"
    } else {
        "0.158.1"
    };
    json!([{
        "tag_name": format!("client-v{version}"),
        "assets": [{
            "name": format!("slim-m-setup-{version}.exe"),
            "browser_download_url": setup_url_of(version),
        }],
    }])
}

async fn stand_in() -> (String, Arc<Github>) {
    let github = Arc::new(Github::default());
    let seen = github.clone();
    let router = Router::new().route(
        "/releases",
        axum::routing::get(move |headers: HeaderMap| async move {
            seen.asked.fetch_add(1, Ordering::SeqCst);
            *seen.headers.lock().unwrap() = Some(headers);
            // Decided before the wait, so a test can change the next answer while this one is held.
            let answer = if seen.down.load(Ordering::SeqCst) {
                (StatusCode::FORBIDDEN, String::new())
            } else {
                (StatusCode::OK, release_list(&seen).to_string())
            };
            let delay = 100 + seen.delay_ms.load(Ordering::SeqCst);
            tokio::time::sleep(Duration::from_millis(delay)).await;
            answer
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

    until_asked(&router, &github, 3).await;
    assert_eq!(get(&router, "windows").await.1, Some(setup_url()));
}

/// Keeps visiting until GitHub has been asked `times` times. Refreshes never
/// overlap, so by then every one before the last has been stored.
async fn until_asked(router: &Router, github: &Github, times: usize) {
    tokio::time::timeout(Duration::from_secs(20), async {
        while github.asked.load(Ordering::SeqCst) < times {
            get(router, "windows").await;
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    })
    .await
    .expect("the release list was not asked for again");
}

#[tokio::test]
async fn a_list_without_a_client_release_keeps_the_file_already_known() {
    let (url, github) = stand_in().await;
    let (router, _guard) = router(ClientDownloads::for_test(&url, Duration::ZERO)).await;
    assert_eq!(get(&router, "windows").await.1, Some(setup_url()));

    github.server_releases_only.store(true, Ordering::SeqCst);

    until_asked(&router, &github, 3).await;
    assert_eq!(get(&router, "windows").await.1, Some(setup_url()));
}

#[tokio::test]
async fn an_old_answer_is_served_at_once_while_one_request_fetches_a_newer_one() {
    let (url, github) = stand_in().await;
    let (router, _guard) = router(ClientDownloads::for_test(&url, Duration::ZERO)).await;
    assert_eq!(get(&router, "windows").await.1, Some(setup_url()));

    github.newer.store(true, Ordering::SeqCst);
    github.delay_ms.store(3000, Ordering::SeqCst);

    let answers = tokio::time::timeout(Duration::from_millis(1500), async {
        tokio::join!(
            get(&router, "windows"),
            get(&router, "windows"),
            get(&router, "windows")
        )
    })
    .await
    .expect("a visitor waited for GitHub although an answer was kept");
    for answer in [answers.0, answers.1, answers.2] {
        assert_eq!(answer.1, Some(setup_url()));
    }
    tokio::time::sleep(Duration::from_millis(500)).await;
    assert_eq!(get(&router, "windows").await.1, Some(setup_url()));
    assert_eq!(github.asked.load(Ordering::SeqCst), 2);

    tokio::time::timeout(Duration::from_secs(20), async {
        while get(&router, "windows").await.1 != Some(setup_url_of("0.159.0")) {
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
    })
    .await
    .expect("the newer answer never arrived");
}

#[tokio::test]
async fn with_only_a_failure_kept_the_visitor_waits_for_the_file() {
    let (url, github) = stand_in().await;
    github.down.store(true, Ordering::SeqCst);
    let (router, _guard) = router(ClientDownloads::for_test(&url, Duration::ZERO)).await;
    assert_eq!(get(&router, "windows").await.1, Some(FALLBACK.to_owned()));

    github.down.store(false, Ordering::SeqCst);

    assert_eq!(get(&router, "windows").await.1, Some(setup_url()));
}

async fn visit(router: &Router, uri: &str) -> axum::response::Response {
    let request = axum::http::Request::builder()
        .uri(uri)
        .body(axum::body::Body::empty())
        .unwrap();
    router.clone().oneshot(request).await.unwrap()
}

async fn assert_refused_with_a_page(response: axum::response::Response) {
    assert_eq!(response.status(), StatusCode::TOO_MANY_REQUESTS);
    let headers = response.headers().clone();
    assert!(
        headers["content-type"]
            .to_str()
            .unwrap()
            .starts_with("text/html")
    );
    assert!(
        headers["retry-after"]
            .to_str()
            .unwrap()
            .parse::<u64>()
            .unwrap()
            >= 1
    );
    assert_eq!(headers["cache-control"], "no-store");
    let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
        .await
        .unwrap();
    let html = String::from_utf8(bytes.to_vec()).unwrap();
    assert!(html.contains("Too many people at once."));
    assert!(html.contains("Try again in a moment."));
}

#[tokio::test]
async fn a_refused_visitor_gets_a_page_and_downloads_have_their_own_bucket() {
    let (router, _guard) = router(ClientDownloads::disabled()).await;

    let mut page = visit(&router, "/invite/nobody").await;
    for _ in 0..10 {
        page = visit(&router, "/invite/nobody").await;
    }
    assert_refused_with_a_page(page).await;
    let json = visit(&router, "/invites/nobody/check").await;
    assert_eq!(json.status(), StatusCode::TOO_MANY_REQUESTS);
    assert_eq!(json.headers()["content-type"], "application/json");

    for _ in 0..20 {
        assert_eq!(
            visit(&router, "/get/windows").await.status(),
            StatusCode::FOUND
        );
    }
    let mut download = visit(&router, "/get/windows").await;
    for _ in 0..5 {
        download = visit(&router, "/get/windows").await;
    }
    assert_refused_with_a_page(download).await;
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
