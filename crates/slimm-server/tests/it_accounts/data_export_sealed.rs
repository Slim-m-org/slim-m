// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! With blob sealing on, a member's export and the files in it never reach the disk as
//! plaintext, and the archive still downloads whole, ranges included.

use std::path::Path;

use axum::http::StatusCode;
use serde_json::json;
use slimm_server::data_key::DataKey;
use slimm_server::media::sealed_blob::BlobKeys;
use slimm_server::media::{Media, Sealing};

use crate::support;
use support::app::general_channel_id;
use support::exports::{Archive, account, upload_png, world_with_media};

const WORDS: &str = "SEALED-EXPORT-NEEDLE-6f1c2e";

fn every_file(root: &Path) -> Vec<Vec<u8>> {
    let mut found = Vec::new();
    for entry in std::fs::read_dir(root).unwrap() {
        let path = entry.unwrap().path();
        if path.is_dir() {
            found.extend(every_file(&path));
        } else {
            found.push(std::fs::read(path).unwrap());
        }
    }
    found
}

#[tokio::test]
async fn a_sealed_member_export_leaves_no_plaintext_and_downloads_whole() {
    let (store, _guard) = support::new_store("slimm-export-sealed").await;
    let sealing = Sealing::with_keys(BlobKeys::derive(&DataKey::from_bytes([8u8; 32])));
    sealing.set_enabled(true);
    let media = Media::for_tests().with_sealing(sealing);
    let root = media.volume_dir().parent().unwrap().to_path_buf();
    let w = world_with_media(store.clone(), media);
    let (alice, _) = account(&store, "alice").await;
    let general = general_channel_id(&store).await;
    let sha = upload_png(&w, &alice).await;
    let (status, _) = w
        .call(
            "POST",
            &format!("/channels/{general}/messages"),
            &alice,
            Some(json!({ "id": uuid::Uuid::now_v7().to_string(), "content": WORDS, "attachment_ids": [sha] })),
        )
        .await;
    assert!(status.is_success());

    let job = w.export(&alice, "member").await;
    let id = job["id"].as_str().unwrap().to_owned();
    w.finished(&alice, &id).await;
    for file in every_file(&root) {
        assert!(
            !file
                .windows(WORDS.len())
                .any(|window| window == WORDS.as_bytes()),
            "a plaintext copy of the member's words reached the media root"
        );
    }

    let (status, bytes) = w.download(&alice, &id).await;
    assert_eq!(status, StatusCode::OK);
    let archive = Archive::parse(&bytes);
    assert!(archive.text("messages.jsonl").contains(WORDS));
    assert!(archive.entries.contains_key(&format!("attachments/{sha}")));
    assert_eq!(
        w.download_range(&alice, &id, "bytes=100-70000").await,
        StatusCode::PARTIAL_CONTENT
    );
}

#[tokio::test]
async fn a_corrupt_blob_is_skipped_and_reported_and_the_export_still_succeeds() {
    let (store, _guard) = support::new_store("slimm-export-corrupt-blob").await;
    let sealing = Sealing::with_keys(BlobKeys::derive(&DataKey::from_bytes([8u8; 32])));
    sealing.set_enabled(true);
    let media = Media::for_tests().with_sealing(sealing);
    let volume = media.volume_dir().to_path_buf();
    let w = world_with_media(store.clone(), media);
    let (alice, _) = account(&store, "alice").await;
    let general = general_channel_id(&store).await;
    let sha = upload_png(&w, &alice).await;
    let (status, _) = w
        .call(
            "POST",
            &format!("/channels/{general}/messages"),
            &alice,
            Some(json!({ "id": uuid::Uuid::now_v7().to_string(), "content": WORDS, "attachment_ids": [sha] })),
        )
        .await;
    assert!(status.is_success());
    for entry in std::fs::read_dir(&volume).unwrap() {
        let path = entry.unwrap().path();
        if path.is_file() {
            let mut bytes = std::fs::read(&path).unwrap();
            let last = bytes.len() - 1;
            bytes[last] ^= 1;
            std::fs::write(&path, bytes).unwrap();
        }
    }

    let job = w.export(&alice, "member").await;
    let id = job["id"].as_str().unwrap().to_owned();
    w.finished(&alice, &id).await;
    let (status, bytes) = w.download(&alice, &id).await;
    assert_eq!(status, StatusCode::OK);
    let archive = Archive::parse(&bytes);
    assert!(archive.text("messages.jsonl").contains(WORDS));
    assert!(!archive.entries.contains_key(&format!("attachments/{sha}")));
    let report: serde_json::Value = serde_json::from_str(&archive.text("report.json")).unwrap();
    assert_eq!(report["attachments_corrupt"], json!([sha]));
    assert_eq!(report["attachments_missing"], json!([]));
}
