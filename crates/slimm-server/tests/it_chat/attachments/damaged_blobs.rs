// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Damaged or missing stored files: a damaged sealed blob answers 500 before any success status
//! goes out, a damaged preview is derived again, and a missing file answers 404.

use std::path::{Path, PathBuf};

use axum::http::StatusCode;
use slimm_server::data_key::DataKey;
use slimm_server::media::sealed_blob::{BlobKeys, HEADER_BYTES};
use slimm_server::media::{Media, Sealing};

use serde_json::json;

use super::compression::{configure, fetch as fetch_space, phone_photo, space_with, upload_as};
use super::previews::{Ready, fetch, jpeg, photo, ready_with};

fn sealed_media() -> Media {
    let sealing = Sealing::with_keys(BlobKeys::derive(&DataKey::from_bytes([3u8; 32])));
    sealing.set_enabled(true);
    Media::for_tests().with_sealing(sealing)
}

fn files_in(dir: &Path) -> Vec<PathBuf> {
    let mut files: Vec<_> = std::fs::read_dir(dir)
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .filter(|path| path.is_file())
        .collect();
    files.sort();
    files
}

fn flip(path: &Path, at: usize) {
    let mut bytes = std::fs::read(path).unwrap();
    bytes[at] ^= 1;
    std::fs::write(path, bytes).unwrap();
}

fn padded_png() -> Vec<u8> {
    let mut bytes = vec![0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
    bytes.extend(std::iter::repeat_n(7u8, 200_000));
    bytes
}

async fn sealed_png() -> (Ready, PathBuf) {
    let media = sealed_media();
    let r = ready_with(media.clone(), "rot.png", padded_png()).await;
    let blob = files_in(media.volume_dir()).pop().expect("one blob");
    (r, blob)
}

#[tokio::test]
async fn a_damaged_first_chunk_answers_500_not_a_success_with_no_bytes() {
    let (r, blob) = sealed_png().await;
    flip(&blob, HEADER_BYTES + 5);

    let (status, _, _) = fetch(&r, "").await;
    assert_eq!(status, StatusCode::INTERNAL_SERVER_ERROR);
}

#[tokio::test]
async fn a_damaged_header_answers_500() {
    let (r, blob) = sealed_png().await;
    flip(&blob, 20);

    let (status, _, _) = fetch(&r, "").await;
    assert_eq!(status, StatusCode::INTERNAL_SERVER_ERROR);
}

#[tokio::test]
async fn a_missing_blob_answers_404() {
    let (r, blob) = sealed_png().await;
    std::fs::remove_file(blob).unwrap();

    let (status, _, _) = fetch(&r, "").await;
    assert_eq!(status, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn a_damaged_sealed_preview_is_derived_again() {
    let media = sealed_media();
    let original = jpeg(&photo(2000, 1500), 92);
    let original_len = original.len();
    let r = ready_with(media.clone(), "holiday.jpg", original).await;
    let (status, _, first) = fetch(&r, "?w=640").await;
    assert_eq!(status, StatusCode::OK);
    let previews = files_in(&media.volume_dir().parent().unwrap().join("previews"));
    assert!(!previews.is_empty(), "a derived preview was written");
    previews
        .iter()
        .for_each(|preview| flip(preview, HEADER_BYTES + 5));

    let (status, _, again) = fetch(&r, "?w=640").await;
    assert_eq!(status, StatusCode::OK);
    assert!(!first.is_empty());
    assert!(
        again.len() < original_len,
        "the derived copy is served, not the original"
    );
}

#[tokio::test]
async fn a_kept_original_whose_file_is_gone_is_not_found() {
    let media = Media::for_tests();
    let space = space_with(media.clone()).await;
    configure(&space, json!({"enabled": true, "keep_original": true})).await;
    let stored = upload_as(&space, "IMG_0001.jpg", phone_photo()).await;
    for entry in std::fs::read_dir(media.volume_dir()).unwrap() {
        let path = entry.unwrap().path();
        if path.to_string_lossy().ends_with(".orig") {
            std::fs::remove_file(path).unwrap();
        }
    }
    let (status, _, _) =
        fetch_space(&space, stored["id"].as_str().unwrap(), "?original=true").await;
    assert_eq!(status, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn a_plain_file_that_is_not_the_recorded_size_is_not_served_as_that_content() {
    let r = ready_with(Media::for_tests(), "cut.png", padded_png()).await;
    let blob = files_in(r.media.volume_dir()).pop().expect("one blob");
    let whole = std::fs::read(&blob).unwrap();
    std::fs::write(&blob, &whole[..10_000]).unwrap();

    let (status, headers, _) = fetch(&r, "").await;

    assert_eq!(status, StatusCode::INTERNAL_SERVER_ERROR);
    assert!(
        headers
            .get("cache-control")
            .is_none_or(|value| !value.to_str().unwrap().contains("immutable")),
        "{headers:?}"
    );
}
