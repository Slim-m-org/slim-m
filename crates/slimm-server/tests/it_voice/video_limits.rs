// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The space's video limits: defaults, the HTTP round trip, the MANAGE_SERVER
//! gate on writes and the settable range. Senders apply them client-side.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::config::Config;
use slimm_server::db;
use slimm_server::store::{
    MAX_VIDEO_BITRATE_KBPS, MIN_VIDEO_BITRATE_KBPS, Store, VideoCodecPreference,
};
use tower::ServiceExt;

use crate::support;
use support::app::{app, json_body, register_id as register, request_authed as request};

async fn harness(name: &str) -> (Store, support::TestDbGuard) {
    let (path, guard) = support::TestDbGuard::new(name);
    let config = Config {
        port: 0,
        database_path: path,
        hash_concurrency: 2,
        ..Config::default()
    };
    let pool = db::connect(&config).await.expect("connect + migrate");
    (Store::new(pool), guard)
}

async fn patch(router: &axum::Router, token: &str, body: Value) -> StatusCode {
    router
        .clone()
        .oneshot(request("PATCH", "/space/video-limits", token, Some(body)))
        .await
        .unwrap()
        .status()
}

#[tokio::test]
async fn the_limits_default_to_automatic() {
    let (s, _guard) = harness("slimm-video-limits-default").await;
    let limits = s.video_limits().await.unwrap();
    assert_eq!(limits.codec, VideoCodecPreference::Auto);
    assert_eq!(limits.max_bitrate_kbps, 0);
}

#[tokio::test]
async fn the_limits_round_trip_over_http() {
    let (s, _guard) = harness("slimm-video-limits-roundtrip").await;
    let admin = register(&s, "root").await;
    let session = s.open_session(admin, "laptop").await.unwrap();
    let router = app(s);

    let body = json!({"codec": "software", "max_bitrate_kbps": 2500});
    assert_eq!(
        patch(&router, &session.access_token, body.clone()).await,
        StatusCode::OK
    );
    let response = router
        .oneshot(request(
            "GET",
            "/space/video-limits",
            &session.access_token,
            None,
        ))
        .await
        .unwrap();
    assert_eq!(json_body(response).await, body);
}

#[tokio::test]
async fn reading_and_writing_the_limits_require_manage_server() {
    let (s, _guard) = harness("slimm-video-limits-forbidden").await;
    let _admin = register(&s, "root").await;
    let member = s.create_user("nia", "Nia").await.unwrap();
    let session = s.open_session(member.id, "phone").await.unwrap();
    let router = app(s);

    let body = json!({"codec": "h264", "max_bitrate_kbps": 0});
    assert_eq!(
        patch(&router, &session.access_token, body).await,
        StatusCode::FORBIDDEN
    );
    let read = router
        .oneshot(request(
            "GET",
            "/space/video-limits",
            &session.access_token,
            None,
        ))
        .await
        .unwrap();
    assert_eq!(read.status(), StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn an_unknown_codec_or_out_of_range_bitrate_is_refused() {
    let (s, _guard) = harness("slimm-video-limits-range").await;
    let admin = register(&s, "root").await;
    let session = s.open_session(admin, "laptop").await.unwrap();
    let router = app(s);

    let bad = [
        json!({"codec": "av1", "max_bitrate_kbps": 0}),
        json!({"codec": "auto", "max_bitrate_kbps": -1}),
        json!({"codec": "auto", "max_bitrate_kbps": MIN_VIDEO_BITRATE_KBPS - 1}),
        json!({"codec": "auto", "max_bitrate_kbps": MAX_VIDEO_BITRATE_KBPS + 1}),
    ];
    for body in bad {
        assert_eq!(
            patch(&router, &session.access_token, body.clone()).await,
            StatusCode::BAD_REQUEST,
            "{body} must be refused"
        );
    }
}

#[tokio::test]
async fn zero_and_both_range_boundaries_are_accepted() {
    let (s, _guard) = harness("slimm-video-limits-boundaries").await;
    let admin = register(&s, "root").await;
    let session = s.open_session(admin, "laptop").await.unwrap();
    let router = app(s);

    for good in [0, MIN_VIDEO_BITRATE_KBPS, MAX_VIDEO_BITRATE_KBPS] {
        let body = json!({"codec": "h264", "max_bitrate_kbps": good});
        assert_eq!(
            patch(&router, &session.access_token, body).await,
            StatusCode::OK,
            "{good} kbps must be accepted"
        );
    }
}
