// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Re-uploading a photo that compresses to a stored attachment leaves its sealed files and their
//! ledger rows as they were, so a backup taken before the re-upload still restores them.

use axum::http::StatusCode;
use serde_json::json;
use sha2::{Digest, Sha256};
use slimm_server::data_key::DataKey;
use slimm_server::media::sealed_blob::BlobKeys;
use slimm_server::media::{Media, Sealing};
use slimm_server::store::Store;
use tower::ServiceExt;

use super::compression::phone_photo;
use crate::attachments::fixtures::*;

fn sealed_media(store: &Store) -> Media {
    let sealing = Sealing::with_keys(BlobKeys::derive(&DataKey::from_bytes([2u8; 32])));
    sealing.set_enabled(true);
    Media::for_tests()
        .with_sealing(sealing)
        .with_ledger(store.blob_ledger())
}

/// The same photo with a comment segment, which compression drops.
fn with_comment(photo: &[u8]) -> Vec<u8> {
    let comment = b"a different camera note";
    let mut out = photo[..2].to_vec();
    out.extend_from_slice(&[0xFF, 0xFE]);
    out.extend_from_slice(&u16::try_from(comment.len() + 2).unwrap().to_be_bytes());
    out.extend_from_slice(comment);
    out.extend_from_slice(&photo[2..]);
    out
}

/// Every sealed row with the bytes of the file it names.
async fn sealed_state(pool: &sqlx::SqlitePool, media: &Media) -> Vec<(String, Vec<u8>, Vec<u8>)> {
    let rows: Vec<(String, Vec<u8>)> =
        sqlx::query_as("SELECT stored_name, stored_sha256 FROM sealed_blobs ORDER BY stored_name")
            .fetch_all(pool)
            .await
            .unwrap();
    rows.into_iter()
        .map(|(name, digest)| {
            let bytes = std::fs::read(media.volume_dir().join(&name)).unwrap();
            (name, digest, bytes)
        })
        .collect()
}

#[tokio::test]
async fn re_uploading_a_compressed_photo_keeps_its_sealed_files_and_rows() {
    let (store, pool, _guard) = new_store_and_pool().await;
    let (admin, _) = register(&store, "root").await;
    let media = sealed_media(&store);
    let app = app_with_media(store.clone(), media.clone());
    let response = app
        .clone()
        .oneshot(request_json(
            "PATCH",
            "/space/media-compression",
            &admin,
            json!({"enabled": true, "keep_original": true}),
        ))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    let photo = phone_photo();
    let first = upload(&app, &admin, "IMG_0001.jpg", photo.clone()).await;
    let id = first["id"].as_str().unwrap().to_owned();
    let before = sealed_state(&pool, &media).await;
    assert_eq!(before.len(), 2, "the copy and its original are sealed");

    for again in [photo.clone(), with_comment(&photo)] {
        let stored = upload(&app, &admin, "IMG_0001.jpg", again).await;
        assert_eq!(
            stored["id"],
            json!(id),
            "the re-upload compresses to the same file"
        );
        assert_eq!(sealed_state(&pool, &media).await, before);
    }
    for (name, digest, bytes) in &before {
        assert_eq!(
            digest,
            &Sha256::digest(bytes).to_vec(),
            "{name} matches its row"
        );
    }
}
