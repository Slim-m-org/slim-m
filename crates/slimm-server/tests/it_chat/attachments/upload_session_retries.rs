// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a client on a bad link meets: a create sent twice, a part cut mid-body, a full disk, and
//! the sessions a client gave up on.

use std::time::{Duration, SystemTime};

use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode};
use serde_json::{Value, json};
use slimm_server::media::{MAX_OPEN_SESSIONS_PER_USER, Media};
use slimm_server::permissions::Permissions;
use tower::ServiceExt;
use uuid::Uuid;

use crate::attachments::fixtures::*;

struct Member {
    app: Router,
    token: String,
    media: Media,
    _guard: crate::support::TestDbGuard,
}

async fn member() -> Member {
    let (store, guard) = new_store().await;
    store
        .create_role(
            "everyone",
            Permissions::VIEW_CHANNEL.union(Permissions::ATTACH_FILES),
            true,
        )
        .await
        .unwrap();
    let media = media_for_test();
    let app = app_with_media(store.clone(), media.clone());
    let (token, _) = register(&store, "alice").await;
    Member {
        app,
        token,
        media,
        _guard: guard,
    }
}

async fn send(app: &Router, request: Request<Body>) -> (StatusCode, Value) {
    let response = app.clone().oneshot(request).await.unwrap();
    let status = response.status();
    let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
        .await
        .unwrap();
    (
        status,
        serde_json::from_slice(&bytes).unwrap_or(Value::Null),
    )
}

async fn create(m: &Member, id: Option<&str>, size: usize) -> (StatusCode, Value) {
    let mut body = json!({"filename": "big.png", "size": size});
    if let Some(id) = id {
        body["id"] = json!(id);
    }
    send(
        &m.app,
        request_json("POST", "/attachments/uploads", &m.token, body),
    )
    .await
}

fn session_dir(m: &Member, id: &str) -> std::path::PathBuf {
    m.media
        .volume_dir()
        .parent()
        .unwrap()
        .join("uploads")
        .join(id)
}

#[tokio::test]
async fn a_create_sent_again_with_its_id_answers_the_session_the_first_opened() {
    let m = member().await;
    let id = Uuid::now_v7().to_string();
    let (status, first) = create(&m, Some(&id), 300).await;
    assert_eq!(status, StatusCode::CREATED);
    assert_eq!(first["id"], json!(id), "the session takes the client's id");
    let (status, _) = send(
        &m.app,
        request_bytes(
            "PUT",
            &format!("/attachments/uploads/{id}?offset=0"),
            &m.token,
            png(92),
        ),
    )
    .await;
    assert_eq!(status, StatusCode::OK);

    let (status, again) = create(&m, Some(&id), 300).await;

    assert_eq!(status, StatusCode::CREATED);
    assert_eq!(again["id"], json!(id));
    assert_eq!(
        again["offset"],
        json!(100),
        "the repeat sees the bytes held"
    );
    let sessions = std::fs::read_dir(session_dir(&m, &id).parent().unwrap())
        .unwrap()
        .count();
    assert_eq!(sessions, 1, "a repeated create opens nothing new");
}

#[tokio::test]
async fn an_id_open_for_another_file_is_refused() {
    let m = member().await;
    let id = Uuid::now_v7().to_string();
    create(&m, Some(&id), 300).await;

    let (status, _) = create(&m, Some(&id), 301).await;

    assert_eq!(status, StatusCode::BAD_REQUEST);
    let (status, _) = create(&m, Some("not-a-uuid"), 300).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn an_empty_session_left_idle_stops_holding_the_open_session_cap() {
    let m = member().await;
    let mut ids = Vec::new();
    for _ in 0..MAX_OPEN_SESSIONS_PER_USER {
        let (status, session) = create(&m, None, 300).await;
        assert_eq!(status, StatusCode::CREATED);
        ids.push(session["id"].as_str().unwrap().to_owned());
    }
    let (status, _) = create(&m, None, 300).await;
    assert_eq!(status, StatusCode::TOO_MANY_REQUESTS, "the cap holds");

    let long_ago = SystemTime::now() - Duration::from_secs(11 * 60);
    for id in &ids {
        std::fs::File::options()
            .write(true)
            .open(session_dir(&m, id).join("data"))
            .unwrap()
            .set_modified(long_ago)
            .unwrap();
    }

    let (status, _) = create(&m, None, 300).await;
    assert_eq!(
        status,
        StatusCode::CREATED,
        "orphans a client gave up on no longer count"
    );
}

#[tokio::test]
async fn a_part_cut_mid_body_answers_a_retryable_408_and_keeps_what_arrived() {
    let m = member().await;
    let (_, session) = create(&m, None, 300).await;
    let id = session["id"].as_str().unwrap().to_owned();
    let cut = futures_util::stream::iter([
        Ok(axum::body::Bytes::from(png(92))),
        Err(std::io::Error::from(std::io::ErrorKind::ConnectionReset)),
    ]);
    let request = Request::builder()
        .method("PUT")
        .uri(format!("/attachments/uploads/{id}?offset=0"))
        .header("authorization", format!("Bearer {}", m.token))
        .body(Body::from_stream(cut))
        .unwrap();

    let (status, body) = send(&m.app, request).await;

    assert_eq!(status, StatusCode::REQUEST_TIMEOUT);
    assert_eq!(body["code"], json!("upload_cut"));
    let (_, now) = send(
        &m.app,
        request_plain("GET", &format!("/attachments/uploads/{id}"), &m.token),
    )
    .await;
    assert_eq!(now["offset"], json!(100), "resume from here");
}

#[tokio::test]
async fn a_full_disk_mid_part_answers_insufficient_storage() {
    let m = member().await;
    let (_, session) = create(&m, None, 300).await;
    let id = session["id"].as_str().unwrap().to_owned();
    let data = session_dir(&m, &id).join("data");
    std::fs::remove_file(&data).unwrap();
    std::os::unix::fs::symlink("/dev/full", &data).unwrap();

    let (status, _) = send(
        &m.app,
        request_bytes(
            "PUT",
            &format!("/attachments/uploads/{id}?offset=0"),
            &m.token,
            png(92),
        ),
    )
    .await;

    assert_eq!(status, StatusCode::INSUFFICIENT_STORAGE);
}
