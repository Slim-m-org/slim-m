// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A voice message sent in resumable parts: the mark rides on the create and comes back on the
//! session and on the finished attachment, exactly as `POST /attachments?voice=true` keeps it.

use axum::http::StatusCode;
use serde_json::{Value, json};

use super::upload_session_races::{complete, member, send};
use crate::attachments::fixtures::*;

fn ogg() -> Vec<u8> {
    let mut bytes = b"OggS".to_vec();
    bytes.extend([0, 7, 1, 2, 3]);
    bytes
}

fn voice_create(size: usize, waveform: Vec<u8>) -> Value {
    json!({
        "filename": "voice.ogg",
        "size": size,
        "voice": true,
        "duration_ms": 4200,
        "waveform": waveform,
    })
}

fn waveform() -> Vec<u8> {
    (0..64).collect()
}

#[tokio::test]
async fn a_voice_message_sent_in_parts_keeps_its_length_and_waveform() {
    let m = member(media_for_test()).await;
    let bytes = ogg();
    let create = voice_create(bytes.len(), waveform());
    let (status, session) = send(
        &m.app,
        request_json("POST", "/attachments/uploads", &m.token, create),
    )
    .await;
    assert_eq!(status, StatusCode::CREATED, "{session}");
    assert_eq!(session["voice"], true, "the server keeps the mark");
    let id = session["id"].as_str().unwrap().to_owned();
    let uri = format!("/attachments/uploads/{id}?offset=0");
    let (status, _) = send(&m.app, request_bytes("PUT", &uri, &m.token, bytes)).await;
    assert_eq!(status, StatusCode::OK);

    let (status, attachment) = complete(&m, &id).await;

    assert_eq!(status, StatusCode::CREATED, "{attachment}");
    assert_eq!(attachment["voice"], true);
    assert_eq!(attachment["duration_ms"], 4200);
    assert_eq!(attachment["waveform"][5], 5);
}

#[tokio::test]
async fn a_file_session_says_nothing_about_voice() {
    let m = member(media_for_test()).await;
    let create = json!({"filename": "a.png", "size": 100});
    let (_, session) = send(
        &m.app,
        request_json("POST", "/attachments/uploads", &m.token, create),
    )
    .await;
    assert!(session.get("voice").is_none(), "{session}");
}

#[tokio::test]
async fn a_voice_session_that_is_not_audio_is_refused_and_dropped() {
    let m = member(media_for_test()).await;
    let bytes = png(92);
    let create = voice_create(bytes.len(), waveform());
    let (_, session) = send(
        &m.app,
        request_json("POST", "/attachments/uploads", &m.token, create),
    )
    .await;
    let id = session["id"].as_str().unwrap().to_owned();
    let uri = format!("/attachments/uploads/{id}?offset=0");
    send(&m.app, request_bytes("PUT", &uri, &m.token, bytes)).await;

    let (status, _) = complete(&m, &id).await;

    assert_eq!(status, StatusCode::BAD_REQUEST);
    let uri = format!("/attachments/uploads/{id}");
    let (status, _) = send(&m.app, request_plain("GET", &uri, &m.token)).await;
    assert_eq!(
        status,
        StatusCode::NOT_FOUND,
        "a refused session holds no slot"
    );
}

#[tokio::test]
async fn a_voice_session_with_a_short_waveform_is_not_opened() {
    let m = member(media_for_test()).await;
    let create = voice_create(100, vec![1, 2, 3]);
    let (status, _) = send(
        &m.app,
        request_json("POST", "/attachments/uploads", &m.token, create),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
}
