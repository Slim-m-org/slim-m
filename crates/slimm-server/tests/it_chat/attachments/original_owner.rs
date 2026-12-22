// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A kept original belongs to the member who uploaded it, even when another member's photo
//! compresses to the very same bytes and so shares the attachment row.

use axum::http::StatusCode;
use serde_json::{Value, json};
use tower::ServiceExt;

use crate::attachments::compression::{
    Space, configure, phone_photo, space, space_with, upload_as,
};
use crate::attachments::fixtures::*;

/// The photo with a comment segment after the start marker: other pixels-identical bytes.
fn photo_commented(comment: &str) -> Vec<u8> {
    let photo = phone_photo();
    let mut out = photo[..2].to_vec();
    out.extend_from_slice(&[0xFF, 0xFE]);
    out.extend_from_slice(&u16::try_from(comment.len() + 2).unwrap().to_be_bytes());
    out.extend_from_slice(comment.as_bytes());
    out.extend_from_slice(&photo[2..]);
    out
}

async fn second_member(space: &Space, username: &str) -> String {
    let account = space
        .store
        .create_account(username, username, "not-a-real-hash")
        .await
        .unwrap();
    space
        .store
        .open_session(account.id, "cli")
        .await
        .unwrap()
        .access_token
}

async fn fetch_as(space: &Space, token: &str, id: &str, query: &str) -> (StatusCode, Vec<u8>) {
    let response = space
        .app
        .clone()
        .oneshot(request_plain(
            "GET",
            &format!("/attachments/{id}{query}"),
            token,
        ))
        .await
        .unwrap();
    let status = response.status();
    let body = axum::body::to_bytes(response.into_body(), usize::MAX)
        .await
        .unwrap();
    (status, body.to_vec())
}

async fn open_channel(space: &Space) -> String {
    space
        .store
        .create_channel("general", "text")
        .await
        .unwrap()
        .id
        .to_string()
}

async fn send_with(space: &Space, token: &str, channel: &str, id: &str) -> Value {
    let response = space
        .app
        .clone()
        .oneshot(request_json(
            "POST",
            &format!("/channels/{channel}/messages"),
            token,
            json!({
                "id": uuid::Uuid::now_v7().to_string(),
                "content": "photo",
                "attachment_ids": [id],
            }),
        ))
        .await
        .unwrap();
    assert!(response.status().is_success(), "{}", response.status());
    json_body(response).await
}

#[tokio::test]
async fn two_members_sharing_compressed_bytes_each_get_only_their_own_original() {
    let space = space().await;
    configure(
        &space,
        json!({"enabled": true, "keep_original": true, "metadata": "keep"}),
    )
    .await;
    let bob = second_member(&space, "bob").await;
    let (alice_photo, bob_photo) = (photo_commented("alice"), photo_commented("bob"));

    let alice_up = upload_as(&space, "IMG_A.jpg", alice_photo.clone()).await;
    let bob_up = upload(&space.app, &bob, "IMG_B.jpg", bob_photo.clone()).await;
    let id = alice_up["id"].as_str().unwrap();
    assert_eq!(
        bob_up["id"], alice_up["id"],
        "the photos must share one row"
    );
    assert!(alice_up["original"].is_object());
    assert!(
        bob_up.get("original").is_none_or(Value::is_null),
        "bob's upload kept no original of his: {bob_up}"
    );

    let (status, original) = fetch_as(&space, &space.member, id, "?original=true").await;
    assert_eq!(status, StatusCode::OK);
    assert_ne!(original, bob_photo);
    assert!(original.windows(5).any(|w| w == b"alice"));

    let (status, body) = fetch_as(&space, &bob, id, "?original=true").await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    assert!(!body.windows(5).any(|w| w == b"alice"));
}

#[tokio::test]
async fn a_second_upload_never_overwrites_the_first_members_original_file() {
    let space = space().await;
    configure(
        &space,
        json!({"enabled": true, "keep_original": true, "metadata": "keep"}),
    )
    .await;
    let bob = second_member(&space, "bob").await;
    let alice_up = upload_as(&space, "IMG_A.jpg", photo_commented("alice")).await;
    let id = alice_up["id"].as_str().unwrap();
    let (_, before) = fetch_as(&space, &space.member, id, "?original=true").await;
    upload(&space.app, &bob, "IMG_B.jpg", photo_commented("bob")).await;
    let (status, after) = fetch_as(&space, &space.member, id, "?original=true").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(after, before);
}

#[tokio::test]
async fn a_reader_of_the_uploaders_message_may_download_that_original() {
    let space = space().await;
    configure(
        &space,
        json!({"enabled": true, "keep_original": true, "metadata": "keep"}),
    )
    .await;
    let bob = second_member(&space, "bob").await;
    let channel = open_channel(&space).await;
    let alice_up = upload_as(&space, "IMG_A.jpg", photo_commented("alice")).await;
    let id = alice_up["id"].as_str().unwrap();
    let message = send_with(&space, &space.member, &channel, id).await;
    assert!(
        message["attachments"][0]["original"].is_object(),
        "{message}"
    );

    let (status, original) = fetch_as(&space, &bob, id, "?original=true").await;
    assert_eq!(status, StatusCode::OK);
    assert!(original.windows(5).any(|w| w == b"alice"));
}

#[tokio::test]
async fn a_message_by_another_uploader_of_the_same_bytes_offers_no_original() {
    let space = space().await;
    configure(
        &space,
        json!({"enabled": true, "keep_original": true, "metadata": "keep"}),
    )
    .await;
    let bob = second_member(&space, "bob").await;
    let alice_up = upload_as(&space, "IMG_A.jpg", photo_commented("alice")).await;
    let id = alice_up["id"].as_str().unwrap();
    upload(&space.app, &bob, "IMG_B.jpg", photo_commented("bob")).await;
    let channel = open_channel(&space).await;
    let message = send_with(&space, &bob, &channel, id).await;
    let original = &message["attachments"][0]["original"];
    assert!(original.is_null(), "{message}");
}

#[tokio::test]
async fn a_stray_original_left_by_a_crash_does_not_replace_a_later_uploads_original() {
    let media = slimm_server::media::Media::for_tests();
    let space = space_with(media.clone()).await;
    configure(
        &space,
        json!({"enabled": true, "keep_original": false, "metadata": "keep"}),
    )
    .await;
    let first = upload_as(&space, "IMG_A.jpg", photo_commented("alice")).await;
    let id = first["id"].as_str().unwrap();
    media
        .write_original(id, b"left by a crash".to_vec())
        .await
        .unwrap();
    configure(
        &space,
        json!({"enabled": true, "keep_original": true, "metadata": "keep"}),
    )
    .await;

    let second = upload_as(&space, "IMG_B.jpg", photo_commented("bob")).await;
    assert_eq!(second["id"], first["id"], "the photos must share one row");

    let (status, original) = fetch_as(&space, &space.member, id, "?original=true").await;
    assert_eq!(status, StatusCode::OK);
    assert!(original.windows(3).any(|w| w == b"bob"));
}
