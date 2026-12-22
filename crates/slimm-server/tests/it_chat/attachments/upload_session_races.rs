// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Sessions two requests reach at once, or a client leaves behind: a part still arriving when its
//! session is removed, a second completion while the first stores the file or just after, a damaged
//! session, and sessions with bytes that nobody came back for.

use std::time::{Duration, SystemTime};

use axum::Router;
use axum::body::{Body, Bytes};
use axum::http::{Request, StatusCode};
use serde_json::{Value, json};
use slimm_server::data_key::DataKey;
use slimm_server::media::sealed_blob::BlobKeys;
use slimm_server::media::{MAX_OPEN_SESSIONS_PER_USER, Media, Sealing};
use slimm_server::permissions::Permissions;
use tokio::sync::mpsc;
use tower::ServiceExt;

use crate::attachments::fixtures::*;

pub(super) struct Member {
    pub(super) app: Router,
    pub(super) token: String,
    pub(super) media: Media,
    _guard: crate::support::TestDbGuard,
}

pub(super) fn sealed_media() -> Media {
    let sealing = Sealing::with_keys(BlobKeys::derive(&DataKey::from_bytes([5u8; 32])));
    sealing.set_enabled(true);
    media_for_test().with_sealing(sealing)
}

pub(super) async fn member(media: Media) -> Member {
    let (store, guard) = new_store().await;
    store
        .create_role(
            "everyone",
            Permissions::VIEW_CHANNEL.union(Permissions::ATTACH_FILES),
            true,
        )
        .await
        .unwrap();
    let app = app_with_media(store.clone(), media.clone());
    let (token, _) = register(&store, "alice").await;
    Member {
        app,
        token,
        media,
        _guard: guard,
    }
}

pub(super) async fn send(app: &Router, request: Request<Body>) -> (StatusCode, Value) {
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

async fn open(m: &Member, size: usize) -> String {
    let body = json!({"filename": "big.png", "size": size});
    let (status, session) = send(
        &m.app,
        request_json("POST", "/attachments/uploads", &m.token, body),
    )
    .await;
    assert_eq!(status, StatusCode::CREATED, "{session}");
    session["id"].as_str().unwrap().to_owned()
}

async fn put(m: &Member, id: &str, offset: usize, bytes: Vec<u8>) -> (StatusCode, Value) {
    let uri = format!("/attachments/uploads/{id}?offset={offset}");
    send(&m.app, request_bytes("PUT", &uri, &m.token, bytes)).await
}

pub(super) fn complete(m: &Member, id: &str) -> impl Future<Output = (StatusCode, Value)> + use<> {
    let app = m.app.clone();
    let request = request_plain(
        "POST",
        &format!("/attachments/uploads/{id}/complete"),
        &m.token,
    );
    async move { send(&app, request).await }
}

fn now_ms() -> i64 {
    let since = SystemTime::now().duration_since(SystemTime::UNIX_EPOCH);
    i64::try_from(since.unwrap().as_millis()).unwrap()
}

fn session_dir(m: &Member, id: &str) -> std::path::PathBuf {
    let activity = m.media.uploads().activity_file(id.parse().unwrap());
    activity.parent().unwrap().to_path_buf()
}

/// A part whose body arrives only as the test feeds it; the channel holds one chunk, so a second
/// send returns once the server has read the first.
fn fed_part(m: &Member, id: &str) -> (Request<Body>, mpsc::Sender<Bytes>) {
    let (feed, chunks) = mpsc::channel::<Bytes>(1);
    let body = futures_util::stream::unfold(chunks, |mut chunks| async move {
        let chunk = chunks.recv().await?;
        Some((Ok::<_, std::io::Error>(chunk), chunks))
    });
    let request = Request::builder()
        .method("PUT")
        .uri(format!("/attachments/uploads/{id}?offset=0"))
        .header("authorization", format!("Bearer {}", m.token))
        .body(Body::from_stream(body))
        .unwrap();
    (request, feed)
}

async fn discard_while_a_part_arrives(media: Media) {
    let m = member(media).await;
    let id = open(&m, 300).await;
    let (request, feed) = fed_part(&m, &id);
    let app = m.app.clone();
    let part = tokio::spawn(async move { send(&app, request).await });
    feed.send(Bytes::from(png(92))).await.unwrap();
    feed.send(Bytes::from(vec![1u8; 50])).await.unwrap();

    let uri = format!("/attachments/uploads/{id}");
    let (status, _) = send(&m.app, request_plain("DELETE", &uri, &m.token)).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    feed.send(Bytes::from(vec![2u8; 50])).await.unwrap();
    drop(feed);

    let (status, body) = part.await.unwrap();
    assert_eq!(
        status,
        StatusCode::NOT_FOUND,
        "the part of a removed session reads as missing: {body}"
    );
    assert!(!session_dir(&m, &id).exists(), "nothing of it is left");
}

#[tokio::test]
async fn a_part_arriving_when_its_plain_session_is_removed_answers_404() {
    discard_while_a_part_arrives(media_for_test()).await;
}

#[tokio::test]
async fn a_part_arriving_when_its_sealed_session_is_removed_answers_404() {
    discard_while_a_part_arrives(sealed_media()).await;
}

#[tokio::test]
async fn a_second_completion_while_the_first_stores_the_file_answers_409_then_the_replay() {
    let m = member(sealed_media()).await;
    let id = open(&m, 300).await;
    put(&m, &id, 0, png(292)).await;
    let placing = m.media.blob_guard().await;
    let first = tokio::spawn(complete(&m, &id));
    tokio::time::sleep(Duration::from_millis(300)).await;
    let second = tokio::spawn(complete(&m, &id));
    tokio::time::sleep(Duration::from_millis(300)).await;
    drop(placing);

    let (first, first_body) = first.await.unwrap();
    let (second, second_body) = second.await.unwrap();

    assert_eq!(first, StatusCode::CREATED, "{first_body}");
    assert_eq!(
        second,
        StatusCode::CONFLICT,
        "the second waits its turn: {second_body}"
    );
    let (again, replay) = complete(&m, &id).await;
    assert_eq!(again, StatusCode::CREATED);
    assert_eq!(replay["id"], first_body["id"]);
}

#[tokio::test]
async fn a_completion_whose_request_is_dropped_still_finishes_for_the_retry() {
    let m = member(sealed_media()).await;
    let id = open(&m, 300).await;
    put(&m, &id, 0, png(292)).await;
    let placing = m.media.blob_guard().await;
    let dropped = tokio::time::timeout(Duration::from_millis(300), complete(&m, &id)).await;
    assert!(dropped.is_err(), "the proxy gives up before the file lands");

    let (status, body) = complete(&m, &id).await;
    assert_eq!(status, StatusCode::CONFLICT, "still being stored: {body}");
    drop(placing);

    let uploads = m.media.uploads();
    let session = id.parse().unwrap();
    for _ in 0..200 {
        if !uploads.is_busy(session) {
            break;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    assert!(!session_dir(&m, &id).exists(), "stored without a request");
    let (status, replay) = complete(&m, &id).await;
    assert_eq!(status, StatusCode::CREATED, "{replay}");
    assert_eq!(replay["size"], 300);
}

#[tokio::test]
async fn a_damaged_session_is_discarded_when_it_is_completed() {
    let m = member(sealed_media()).await;
    let id = open(&m, 300).await;
    put(&m, &id, 0, png(292)).await;
    let pending = session_dir(&m, &id).join("pending");
    let mut bytes = std::fs::read(&pending).unwrap();
    let last = bytes.len() - 1;
    bytes[last] ^= 1;
    std::fs::write(&pending, bytes).unwrap();

    let (status, body) = complete(&m, &id).await;

    assert_eq!(status, StatusCode::NOT_FOUND, "send it again: {body}");
    let uri = format!("/attachments/uploads/{id}");
    let (status, _) = send(&m.app, request_plain("GET", &uri, &m.token)).await;
    assert_eq!(status, StatusCode::NOT_FOUND, "it no longer holds a slot");
}

#[tokio::test]
async fn sessions_with_bytes_left_idle_an_hour_stop_holding_the_cap() {
    let m = member(media_for_test()).await;
    let mut ids = Vec::new();
    for _ in 0..MAX_OPEN_SESSIONS_PER_USER {
        let id = open(&m, 300).await;
        let (status, _) = put(&m, &id, 0, png(92)).await;
        assert_eq!(status, StatusCode::OK);
        ids.push(id);
    }
    let body = json!({"filename": "big.png", "size": 300});
    let create = || request_json("POST", "/attachments/uploads", &m.token, body.clone());
    let (status, _) = send(&m.app, create()).await;
    assert_eq!(status, StatusCode::TOO_MANY_REQUESTS, "the cap holds");

    let long_ago = SystemTime::now() - Duration::from_secs(61 * 60);
    for id in &ids {
        let activity = m.media.uploads().activity_file(id.parse().unwrap());
        std::fs::File::options()
            .write(true)
            .open(activity)
            .unwrap()
            .set_modified(long_ago)
            .unwrap();
    }

    let (status, _) = send(&m.app, create()).await;
    assert_eq!(
        status,
        StatusCode::CREATED,
        "nobody is coming back for them"
    );
    let swept = m.media.uploads().sweep_expired(now_ms()).await.unwrap();
    assert_eq!(
        swept, MAX_OPEN_SESSIONS_PER_USER,
        "and the sweep drops them"
    );
}

/// The second checks the session while the first is storing it and claims it once the first is
/// done; it finds the session gone and must answer the first one's attachment, or the client
/// sends the whole file again.
#[tokio::test]
async fn a_completion_that_claims_the_session_just_after_another_finished_it_answers_the_replay() {
    let m = member(media_for_test()).await;
    let id = open(&m, 300).await;
    put(&m, &id, 0, png(292)).await;
    let uploads = m.media.uploads();
    let placing = m.media.blob_guard().await;
    let first = tokio::spawn(complete(&m, &id));
    while !uploads.is_busy(id.parse().unwrap()) {
        tokio::time::sleep(Duration::from_millis(5)).await;
    }
    let held = uploads.hold_completions().await;
    let second = tokio::spawn(complete(&m, &id));
    tokio::time::sleep(Duration::from_millis(300)).await;
    drop(placing);
    let (first, first_body) = first.await.unwrap();
    assert_eq!(first, StatusCode::CREATED, "{first_body}");
    drop(held);

    let (second, second_body) = second.await.unwrap();

    assert_eq!(
        second,
        StatusCode::CREATED,
        "the session it checked was completed meanwhile: {second_body}"
    );
    assert_eq!(second_body["id"], first_body["id"]);
}

#[tokio::test]
async fn a_write_a_dropped_part_left_pending_cannot_push_the_next_part_out_of_place() {
    let m = member(media_for_test()).await;
    let id = open(&m, 64).await;
    let (request, feed) = fed_part(&m, &id);
    let app = m.app.clone();
    let part = tokio::spawn(async move { send(&app, request).await });
    feed.send(Bytes::from_static(b"AAAA")).await.unwrap();
    feed.send(Bytes::from_static(b"CCCC")).await.unwrap();
    tokio::time::sleep(Duration::from_millis(200)).await;

    let data = session_dir(&m, &id).join("data");
    let mut late = std::fs::OpenOptions::new()
        .append(true)
        .open(&data)
        .unwrap();
    std::io::Write::write_all(&mut late, b"ZZ").unwrap();
    feed.send(Bytes::from_static(b"BBBB")).await.unwrap();
    drop(feed);

    part.await.unwrap();
    assert_eq!(std::fs::read(&data).unwrap(), b"AAAACCCCBBBB");
}
