// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Plain http from outside the local network raises an admin alert, and only an https request
//! (by the trusted proxy's word) gets HSTS.
#![allow(dead_code)]

use std::time::Duration;

use axum::Router;
use axum::http::{Request, StatusCode};
use slimm_server::admin_alerts::{Monitor, MonitorSettings};
use slimm_server::ratelimit::RateLimiter;
use slimm_server::state::AppState;
use tower::ServiceExt;

use crate::support;
use crate::totp_support::new_store;

struct Rig {
    state: AppState,
    router: Router,
    _guard: support::TestDbGuard,
}

async fn rig(prefix: &str, hops: usize) -> Rig {
    let (store, _auth, guard) = new_store(prefix).await;
    let state = support::app::builder(store)
        .limiter(RateLimiter::with_trusted_hops(hops))
        .build();
    let router = slimm_server::http::router(state.clone());
    Rig {
        state,
        router,
        _guard: guard,
    }
}

impl Rig {
    async fn get(&self, peer: &str, headers: &[(&str, &str)]) -> axum::response::Response {
        let mut builder = Request::builder().method("GET").uri("/healthz");
        for (name, value) in headers {
            builder = builder.header(*name, *value);
        }
        let mut request = builder.body(axum::body::Body::empty()).unwrap();
        let peer: std::net::SocketAddr = peer.parse().unwrap();
        request
            .extensions_mut()
            .insert(axum::extract::ConnectInfo(peer));
        let response = self.router.clone().oneshot(request).await.unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        response
    }

    async fn plain_http_alert_open(&self) -> bool {
        let (dir, _dir_guard) = support::TestDirGuard::new("slimm-plain-http-status");
        std::fs::create_dir_all(&dir).unwrap();
        let settings = MonitorSettings {
            data_dir: std::env::temp_dir(),
            backup_status_dir: Some(dir.to_string_lossy().into_owned()),
            min_disk_free_mb: 0,
            managed: false,
        };
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_millis() as i64;
        Monitor::new(&self.state, settings)
            .tick(now, Duration::from_secs(60))
            .await;
        let alerts = self.state.store.list_admin_alerts(0).await.unwrap();
        alerts
            .iter()
            .any(|a| a.kind == "plain_http" && a.resolved_at.is_none())
    }
}

fn hsts(response: &axum::response::Response) -> Option<String> {
    response
        .headers()
        .get("strict-transport-security")
        .map(|v| v.to_str().unwrap().to_owned())
}

#[tokio::test]
async fn a_plain_request_from_the_internet_through_the_proxy_raises_an_alert() {
    let rig = rig("slimm-plain-http-alert", 1).await;
    let response = rig
        .get(
            "127.0.0.1:4000",
            &[
                ("x-forwarded-proto", "http"),
                ("x-forwarded-for", "203.0.113.5"),
            ],
        )
        .await;
    assert_eq!(hsts(&response), None, "plain http never gets HSTS");
    assert!(rig.plain_http_alert_open().await);
}

#[tokio::test]
async fn a_direct_connection_from_a_public_address_raises_an_alert() {
    let rig = rig("slimm-plain-http-direct", 1).await;
    rig.get("203.0.113.9:4000", &[("x-forwarded-proto", "https")])
        .await;
    assert!(rig.plain_http_alert_open().await);
}

#[tokio::test]
async fn local_callers_and_local_host_names_raise_nothing() {
    let rig = rig("slimm-plain-http-local", 1).await;
    for (peer, headers) in [
        (
            "127.0.0.1:4000",
            vec![
                ("x-forwarded-proto", "http"),
                ("x-forwarded-for", "192.168.1.5"),
            ],
        ),
        (
            "127.0.0.1:4000",
            vec![
                ("x-forwarded-proto", "http"),
                ("x-forwarded-for", "fe80::1"),
            ],
        ),
        (
            "127.0.0.1:4000",
            vec![
                ("x-forwarded-proto", "http"),
                ("x-forwarded-for", "100.64.1.1"),
            ],
        ),
        ("203.0.113.9:4000", vec![("host", "nas.lan:8080")]),
        ("203.0.113.9:4000", vec![("host", "192.168.1.20:8080")]),
    ] {
        rig.get(peer, &headers).await;
    }
    assert!(!rig.plain_http_alert_open().await);
}

#[tokio::test]
async fn an_https_request_gets_conservative_hsts_and_no_alert() {
    let rig = rig("slimm-plain-http-https", 2).await;
    let response = rig
        .get(
            "127.0.0.1:4000",
            &[
                ("x-forwarded-proto", "https, http"),
                ("x-forwarded-for", "203.0.113.5, 172.18.0.2"),
            ],
        )
        .await;
    let value = hsts(&response).expect("https responses carry HSTS");
    assert_eq!(value, "max-age=15552000");
    assert!(!rig.plain_http_alert_open().await);
}

#[tokio::test]
async fn a_forged_proto_header_from_an_untrusted_peer_earns_no_hsts() {
    let rig = rig("slimm-plain-http-forged", 1).await;
    let response = rig
        .get("203.0.113.9:4000", &[("x-forwarded-proto", "https")])
        .await;
    assert_eq!(hsts(&response), None);
}

#[tokio::test]
async fn without_trusted_hops_the_proto_header_is_not_believed() {
    let rig = rig("slimm-plain-http-no-hops", 0).await;
    let response = rig
        .get("127.0.0.1:4000", &[("x-forwarded-proto", "https")])
        .await;
    assert_eq!(hsts(&response), None);
}
