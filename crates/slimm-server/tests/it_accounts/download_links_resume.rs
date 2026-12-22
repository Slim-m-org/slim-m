// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A download link lives for a minute, but a browser resuming a file it already started may carry on for hours.

use axum::http::{HeaderMap, StatusCode};
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use hmac::{Hmac, Mac};
use serde_json::json;
use sha2::Sha256;
use tower::ServiceExt;

use crate::support;
use support::exports::{World, account, world};

const HOUR_MS: i64 = 60 * 60 * 1000;

fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64
}

/// A link for export `id` signed the way the server signs one, that expired `ago_ms` ago.
async fn expired_link(w: &World, token: &str, id: &str, ago_ms: i64) -> String {
    let session = w
        .store
        .authenticate(token)
        .await
        .unwrap()
        .unwrap()
        .session_id;
    let user = w.store.authenticate(token).await.unwrap().unwrap().user_id;
    let claims = json!({
        "user": user.to_string(),
        "session": session.to_string(),
        "target": { "kind": "export", "id": id },
        "expires_at": now_ms() - ago_ms,
    });
    let payload = URL_SAFE_NO_PAD.encode(claims.to_string());
    let key = w.store.download_link_key().await.unwrap();
    let mut mac = <Hmac<Sha256>>::new_from_slice(&key).unwrap();
    mac.update(payload.as_bytes());
    let tag = URL_SAFE_NO_PAD.encode(mac.finalize().into_bytes());
    format!("/downloads/{payload}.{tag}")
}

async fn get(w: &World, path: &str, headers: &[(&str, &str)]) -> (StatusCode, HeaderMap, Vec<u8>) {
    let mut builder = axum::http::Request::builder().uri(path);
    for (name, value) in headers {
        builder = builder.header(*name, *value);
    }
    let response = w
        .router
        .clone()
        .oneshot(builder.body(axum::body::Body::empty()).unwrap())
        .await
        .unwrap();
    let (status, headers) = (response.status(), response.headers().clone());
    let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
        .await
        .unwrap();
    (status, headers, bytes.to_vec())
}

#[tokio::test]
async fn a_resumed_download_outlives_its_link_but_nothing_else_does() {
    let (store, _guard) = support::new_store("slimm-link-resume").await;
    let w = world(store.clone());
    let (alice, _) = account(&store, "alice").await;
    let job = w.export(&alice, "member").await;
    let id = job["id"].as_str().unwrap();
    let (_, expected) = w.download(&alice, id).await;
    let old = expired_link(&w, &alice, id, 2 * 60 * 1000).await;

    let (status, headers, part) = get(&w, &old, &[("range", "bytes=10-")]).await;
    assert_eq!(status, StatusCode::PARTIAL_CONTENT);
    assert_eq!(part, expected[10..]);
    let etag = headers["etag"].to_str().unwrap().to_owned();

    for (what, request) in [
        ("a whole request", vec![]),
        ("a range from the start", vec![("range", "bytes=0-")]),
        (
            "a range of a file that changed",
            vec![("range", "bytes=10-"), ("if-range", "\"other\"")],
        ),
        ("several ranges", vec![("range", "bytes=1-,0-")]),
        ("a range without a dash", vec![("range", "bytes=1")]),
        ("a range with a broken end", vec![("range", "bytes=1-x")]),
        (
            "a suffix longer than the file",
            vec![("range", "bytes=-999999999")],
        ),
        (
            "a spaced suffix longer than the file",
            vec![("range", "bytes= -999999999")],
        ),
    ] {
        assert_eq!(
            get(&w, &old, &request).await.0,
            StatusCode::NOT_FOUND,
            "{what}"
        );
    }
    let (status, _, _) = get(&w, &old, &[("range", "bytes=10-"), ("if-range", &etag)]).await;
    assert_eq!(status, StatusCode::PARTIAL_CONTENT);

    let ancient = expired_link(&w, &alice, id, 7 * HOUR_MS).await;
    assert_eq!(
        get(&w, &ancient, &[("range", "bytes=10-")]).await.0,
        StatusCode::NOT_FOUND
    );

    let ctx = store.authenticate(&alice).await.unwrap().unwrap();
    store.revoke_session(ctx.session_id).await.unwrap();
    assert_eq!(
        get(&w, &old, &[("range", "bytes=10-")]).await.0,
        StatusCode::NOT_FOUND,
        "signing out ends a resumable link too"
    );
}
