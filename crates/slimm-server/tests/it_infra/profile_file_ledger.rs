// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Every profile picture has a `profile_files` row naming the file it is stored as, with that
//! file's size and sha256, so the backup can tell a changed picture from a damaged one (D8).

use std::io::Cursor;

use axum::body::Body;
use axum::http::{Request, StatusCode};
use image::{DynamicImage, ImageBuffer, ImageFormat, Rgb};
use sha2::{Digest, Sha256};
use slimm_server::data_key::DataKey;
use slimm_server::media::sealed_blob::BlobKeys;
use slimm_server::media::{Media, Sealing};
use slimm_server::profile_sweep::reconcile_profile_files;
use slimm_server::store::Store;
use sqlx::SqlitePool;
use tower::ServiceExt;

use crate::support;
use support::app::{builder, register_id_token};

const USER: &str = "0190a000-0000-7000-8000-000000000001";

fn sealed(media: Media) -> Media {
    let sealing = Sealing::with_keys(BlobKeys::derive(&DataKey::from_bytes([4u8; 32])));
    sealing.set_enabled(true);
    media.with_sealing(sealing)
}

async fn row(pool: &SqlitePool, name: &str) -> Option<(String, i64, Vec<u8>)> {
    sqlx::query_as(
        "SELECT stored_name, stored_size, stored_sha256 FROM profile_files WHERE name = ?",
    )
    .bind(name)
    .fetch_optional(pool)
    .await
    .unwrap()
}

fn avatars(media: &Media) -> std::path::PathBuf {
    media.volume_dir().parent().unwrap().join("avatars")
}

/// The row names the file on disk and holds that file's own size and sha256.
async fn assert_recorded(pool: &SqlitePool, media: &Media, name: &str, stored: &str) {
    let (stored_name, size, digest) = row(pool, name).await.expect("a row for the picture");
    assert_eq!(stored_name, stored);
    let bytes = std::fs::read(avatars(media).join(stored)).unwrap();
    assert_eq!(size as usize, bytes.len());
    assert_eq!(digest, Sha256::digest(&bytes).to_vec());
}

fn png() -> Vec<u8> {
    let img = ImageBuffer::from_pixel(64, 64, Rgb([20u8, 90, 160]));
    let mut out = Cursor::new(Vec::new());
    DynamicImage::ImageRgb8(img)
        .write_to(&mut out, ImageFormat::Png)
        .unwrap();
    out.into_inner()
}

fn request(method: &str, uri: &str, token: &str, body: Vec<u8>) -> Request<Body> {
    Request::builder()
        .method(method)
        .uri(uri)
        .header("authorization", format!("Bearer {token}"))
        .body(Body::from(body))
        .unwrap()
}

#[tokio::test]
async fn an_uploaded_picture_of_each_kind_is_recorded_and_a_delete_drops_the_row() {
    let (store, pool, _db) = support::new_store_with_pool("slimm-profile-ledger-http").await;
    let (root, _dir) = support::TestDirGuard::new("slimm-profile-ledger-http");
    let media = Media::new(&root, 10 << 20)
        .unwrap()
        .with_ledger(store.blob_ledger());
    let router = builder(store.clone()).media(media.clone()).router();
    let (id, token) = register_id_token(&store, "alice").await;
    let (avatar, banner) = (id.to_string(), format!("banner-{id}"));

    let tile = format!("call-tile-{id}");

    for route in ["/me/avatar", "/me/banner", "/me/call-tile-picture"] {
        let response = router
            .clone()
            .oneshot(request("POST", route, &token, png()))
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::OK, "{route}");
    }
    assert_recorded(&pool, &media, &avatar, &avatar).await;
    assert_recorded(&pool, &media, &banner, &banner).await;
    assert_recorded(&pool, &media, &tile, &tile).await;

    let response = router
        .oneshot(request("DELETE", "/me/avatar", &token, Vec::new()))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::NO_CONTENT);
    assert!(row(&pool, &avatar).await.is_none());
    assert!(row(&pool, &banner).await.is_some());
}

#[tokio::test]
async fn a_sealed_picture_records_its_ciphertext_and_a_replacement_moves_the_row() {
    let (store, pool, _db) = support::new_store_with_pool("slimm-profile-ledger-sealed").await;
    let media = sealed(Media::for_tests()).with_ledger(store.blob_ledger());
    let sealed_name = format!("{USER}.sealed");

    media.write_avatar(USER, b"face".to_vec()).await.unwrap();
    assert_recorded(&pool, &media, USER, &sealed_name).await;
    let (_, _, first) = row(&pool, USER).await.unwrap();

    media
        .write_avatar(USER, b"another face".to_vec())
        .await
        .unwrap();
    assert_recorded(&pool, &media, USER, &sealed_name).await;
    assert_ne!(row(&pool, USER).await.unwrap().2, first);

    media.write_space_icon(b"icon".to_vec()).await.unwrap();
    assert_recorded(&pool, &media, "space-icon", "space-icon.sealed").await;
    media.delete_space_icon().await.unwrap();
    assert!(row(&pool, "space-icon").await.is_none());
}

#[tokio::test]
async fn sealing_a_plain_picture_moves_its_row_to_the_sealed_file() {
    let (store, pool, _db) = support::new_store_with_pool("slimm-profile-ledger-seal").await;
    let media = sealed(Media::for_tests()).with_ledger(store.blob_ledger());
    media.sealing().set_enabled(false);
    media
        .write_user_banner(USER, b"banner".to_vec())
        .await
        .unwrap();
    let banner = format!("banner-{USER}");
    assert_recorded(&pool, &media, &banner, &banner).await;

    media.sealing().set_enabled(true);
    assert!(media.seal_profile_file(&banner).await.unwrap());

    assert_recorded(&pool, &media, &banner, &format!("{banner}.sealed")).await;
}

#[tokio::test]
async fn removing_an_orphaned_picture_by_file_name_drops_its_row() {
    let (store, pool, _db) = support::new_store_with_pool("slimm-profile-ledger-orphan").await;
    let media = sealed(Media::for_tests()).with_ledger(store.blob_ledger());
    media
        .write_linked_avatar("discord", USER, b"linked".to_vec())
        .await
        .unwrap();
    let linked = format!("link-discord-{USER}");
    assert!(row(&pool, &linked).await.is_some());

    media
        .remove_profile_file(&format!("{linked}.sealed"))
        .await
        .unwrap();

    assert!(row(&pool, &linked).await.is_none());
}

/// A picture from before the table existed gets its row from the sweep; a sealed one that does
/// not open never does, so a damaged file is never the digest the backup trusts.
#[tokio::test]
async fn the_sweep_records_pictures_written_before_the_ledger_but_not_a_damaged_one() {
    let (store, pool, _db): (Store, _, _) =
        support::new_store_with_pool("slimm-profile-ledger-backfill").await;
    let unrecorded = sealed(Media::for_tests());
    unrecorded
        .write_avatar(USER, b"face".to_vec())
        .await
        .unwrap();
    unrecorded
        .write_user_banner(USER, b"banner".to_vec())
        .await
        .unwrap();
    unrecorded.sealing().set_enabled(false);
    unrecorded
        .write_space_banner(b"space banner".to_vec())
        .await
        .unwrap();
    let banner = avatars(&unrecorded).join(format!("banner-{USER}.sealed"));
    let mut damaged = std::fs::read(&banner).unwrap();
    damaged[50] ^= 1;
    std::fs::write(&banner, damaged).unwrap();
    let media = unrecorded.clone().with_ledger(store.blob_ledger());

    assert_eq!(reconcile_profile_files(&store, &media).await.unwrap(), 2);

    assert_recorded(&pool, &media, USER, &format!("{USER}.sealed")).await;
    assert_recorded(&pool, &media, "space-banner", "space-banner").await;
    assert!(row(&pool, &format!("banner-{USER}")).await.is_none());
    assert_eq!(
        media.unproven_profile_files(),
        [format!("banner-{USER}.sealed")],
        "named for the admin alert"
    );
    assert_eq!(
        reconcile_profile_files(&store, &media).await.unwrap(),
        0,
        "a recorded picture is left as it is"
    );
}

/// A crash between replacing a picture and recording it left the row naming the old file, and
/// nothing repaired it (E10). The sweep brings the row in line with a sealed file that opens.
#[tokio::test]
async fn the_sweep_records_a_picture_whose_row_a_crash_left_behind() {
    let (store, pool, _db) = support::new_store_with_pool("slimm-profile-ledger-stale").await;
    let media = sealed(Media::for_tests()).with_ledger(store.blob_ledger());
    media.write_avatar(USER, b"face".to_vec()).await.unwrap();
    let (_, _, before) = row(&pool, USER).await.unwrap();
    let no_record = sealed_like(&media);
    no_record
        .write_avatar(USER, b"the face the crash left unrecorded".to_vec())
        .await
        .unwrap();
    assert_eq!(
        row(&pool, USER).await.unwrap().2,
        before,
        "the crash left the old row"
    );

    slimm_server::run_attachment_sweep_pass(&store, &media).await;

    assert_recorded(&pool, &media, USER, &format!("{USER}.sealed")).await;
}

/// A plain picture proves nothing about itself, so one that differs from its row is left for the
/// backup to report rather than becoming the digest it trusts.
#[tokio::test]
async fn a_plain_picture_that_differs_from_its_row_is_not_recorded_over_it() {
    let (store, pool, _db) = support::new_store_with_pool("slimm-profile-ledger-plain").await;
    let media = Media::for_tests().with_ledger(store.blob_ledger());
    media.write_space_icon(b"icon".to_vec()).await.unwrap();
    let recorded = row(&pool, "space-icon").await.unwrap();
    std::fs::write(avatars(&media).join("space-icon"), b"icoN").unwrap();

    slimm_server::run_attachment_sweep_pass(&store, &media).await;

    assert_eq!(row(&pool, "space-icon").await.unwrap(), recorded);
}

/// The same media root and keys with no ledger, as a server that died before it recorded.
fn sealed_like(media: &Media) -> Media {
    media.clone().with_ledger(Default::default())
}
