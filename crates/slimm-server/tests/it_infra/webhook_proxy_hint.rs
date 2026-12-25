// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The call server delivers its webhooks past the proxy, so those requests say nothing about
//! `SLIMM_TRUST_PROXY_HOPS` and log no warning about it.

use std::net::SocketAddr;

use axum::body::Body;
use axum::extract::ConnectInfo;
use axum::http::Request;
use slimm_server::config::Config;
use slimm_server::db;
use slimm_server::ratelimit::RateLimiter;
use slimm_server::store::Store;
use tower::ServiceExt;

use crate::support;
use support::log_capture::capture;

#[tokio::test]
async fn a_webhook_from_the_call_server_logs_no_forwarding_warning() {
    let (path, _guard) = support::TestDbGuard::new("slimm-webhook-hint");
    let config = Config {
        port: 0,
        database_path: path,
        hash_concurrency: 2,
        ..Config::default()
    };
    let store = Store::new(db::connect(&config).await.expect("connect + migrate"));
    let app = support::app::builder(store)
        .limiter(RateLimiter::with_trusted_hops(1))
        .router();
    let (log, _capturing) = capture();

    let mut webhook = Request::post("/voice/webhook")
        .body(Body::from("{}"))
        .unwrap();
    let peer: SocketAddr = "172.20.0.3:40000".parse().unwrap();
    webhook.extensions_mut().insert(ConnectInfo(peer));
    app.oneshot(webhook).await.unwrap();

    assert!(!log.text().contains("X-Forwarded-For"), "{}", log.text());
}
