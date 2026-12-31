// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The videos stored before their sizes were kept get them by one quiet walk, sealed ones too, and
//! no file is looked into twice.

use std::time::Duration;

use sha2::{Digest, Sha256};
use slimm_server::data_key::DataKey;
use slimm_server::media::sealed_blob::BlobKeys;
use slimm_server::media::{Media, Sealing, to_hex};
use slimm_server::store::Store;
use slimm_server::video_sizes::measure_stored_videos;

use crate::attachments::fixtures::*;
use crate::support::video_files::{Clip, mp4, phone_video, webm};

/// Stores `bytes` as a server from before did, without a word about their size.
async fn stored(store: &Store, media: &Media, kind: &str, bytes: &[u8]) -> Vec<u8> {
    let sha = Sha256::digest(bytes).to_vec();
    let (hex, len) = (to_hex(&sha), bytes.len() as i64);
    media.write_attachment(&hex, bytes.to_vec()).await.unwrap();
    let row = store.store_attachment(&sha, len, kind, "old", None);
    row.await.unwrap();
    sha
}

async fn size(store: &Store, sha: &[u8]) -> Option<(u32, u32)> {
    let summary = store.attachment_summary(sha).await.unwrap().unwrap();
    summary.video.map(|size| (size.width, size.height))
}

async fn walk(store: &Store, media: &Media) -> usize {
    let looked_into = measure_stored_videos(store, media, Duration::ZERO);
    looked_into.await.unwrap()
}

#[tokio::test]
async fn stored_videos_get_their_sizes_once() {
    let (store, _guard) = new_store().await;
    let media = Media::for_tests();
    let phone = stored(&store, &media, "video/mp4", &phone_video()).await;
    let small = webm(&[(0xB0, 320), (0xBA, 180)]);
    let small = stored(&store, &media, "video/webm", &small).await;
    let junk = stored(&store, &media, "video/mp4", b"\0\0\0\x18ftypisom junk").await;
    let photo = stored(&store, &media, "image/png", &png(9)).await;

    assert_eq!(walk(&store, &media).await, 3, "the photo is no video");
    assert_eq!(size(&store, &phone).await, Some((1080, 1920)));
    assert_eq!(size(&store, &small).await, Some((320, 180)));
    assert_eq!(size(&store, &junk).await, None);
    assert_eq!(size(&store, &photo).await, None);
    assert_eq!(walk(&store, &media).await, 0, "nothing is read again");
}

#[tokio::test]
async fn the_walk_goes_on_past_more_than_one_batch_and_finds_what_came_later() {
    let (store, _guard) = new_store().await;
    let media = Media::for_tests();
    let clip = |side: u16| {
        mp4(&Clip {
            pixels: (side, 100),
            ..Clip::default()
        })
    };
    for side in 0..60 {
        stored(&store, &media, "video/mp4", &clip(100 + side)).await;
    }
    assert_eq!(walk(&store, &media).await, 60);
    let late = stored(&store, &media, "video/mp4", &clip(777)).await;
    assert_eq!(walk(&store, &media).await, 1);
    assert_eq!(size(&store, &late).await, Some((777, 100)));
}

#[tokio::test]
async fn a_sealed_video_is_read_and_a_damaged_one_is_given_up() {
    let (store, _guard) = new_store().await;
    let (root, _dir) = crate::support::TestDirGuard::new("slimm-video-sizes");
    let keys = BlobKeys::derive(&DataKey::from_bytes([3; 32]));
    let media = Media::new(&root, 1 << 20)
        .unwrap()
        .with_sealing(Sealing::with_keys(keys))
        .with_ledger(store.blob_ledger());
    media.sealing().set_enabled(true);
    // Its header lies at the end, past the first sealed piece.
    let long = |last: u8| {
        let mut bytes = phone_video();
        let at = bytes.windows(4).position(|four| four == b"free").unwrap() - 4;
        let mut room = (150_000u32).to_be_bytes().to_vec();
        room.extend(b"free");
        room.resize(150_000, last);
        bytes.splice(at..at, room);
        bytes
    };
    let whole = stored(&store, &media, "video/mp4", &long(1)).await;
    let on_disk = |root: &std::path::Path| -> Vec<std::path::PathBuf> {
        let files = std::fs::read_dir(root.join("attachments")).unwrap();
        files.map(|file| file.unwrap().path()).collect()
    };
    let before = on_disk(&root);
    let damaged = stored(&store, &media, "video/mp4", &long(2)).await;
    let mut files = on_disk(&root);
    files.retain(|file| !before.contains(file));
    assert_eq!(files.len(), 1, "{files:?}");
    let mut bytes = std::fs::read(&files[0]).unwrap();
    assert!(
        !bytes.windows(4).any(|four| four == b"moov"),
        "it is sealed"
    );
    let last = bytes.len() - 1;
    bytes[last] ^= 1;
    std::fs::write(&files[0], bytes).unwrap();

    assert_eq!(walk(&store, &media).await, 2);
    assert_eq!(size(&store, &whole).await, Some((1080, 1920)));
    assert_eq!(size(&store, &damaged).await, None);
    assert_eq!(walk(&store, &media).await, 0);
}

#[tokio::test]
async fn a_file_that_is_away_is_looked_for_again_after_the_next_start() {
    let (store, _guard) = new_store().await;
    let media = Media::for_tests();
    let bytes = phone_video();
    let sha = stored(&store, &media, "video/mp4", &bytes).await;
    media.delete_attachment(&to_hex(&sha)).await.unwrap();
    assert_eq!(walk(&store, &media).await, 1);
    assert_eq!(size(&store, &sha).await, None);

    let hex = to_hex(&sha);
    media.write_attachment(&hex, bytes).await.unwrap();
    assert_eq!(walk(&store, &media).await, 1);
    assert_eq!(size(&store, &sha).await, Some((1080, 1920)));
}

#[tokio::test]
async fn the_walk_ends_at_the_first_size_it_cannot_write() {
    let (store, pool, _guard) = new_store_and_pool().await;
    let media = Media::for_tests();
    stored(&store, &media, "video/mp4", &phone_video()).await;
    let small = webm(&[(0xB0, 320), (0xBA, 180)]);
    stored(&store, &media, "video/webm", &small).await;
    let full = "CREATE TRIGGER full BEFORE INSERT ON attachment_video_sizes
                BEGIN SELECT RAISE(ABORT, 'disk full'); END";
    sqlx::query(full).execute(&pool).await.unwrap();

    let walked = measure_stored_videos(&store, &media, Duration::ZERO).await;
    assert!(walked.is_err(), "{walked:?}");
}

#[tokio::test]
async fn a_size_goes_with_its_file() {
    let (store, pool, _guard) = new_store_and_pool().await;
    let media = Media::for_tests();
    let sha = stored(&store, &media, "video/mp4", &phone_video()).await;
    walk(&store, &media).await;
    sqlx::query("UPDATE attachments SET created_at = 0")
        .execute(&pool)
        .await
        .unwrap();
    let freed = store.sweep_orphaned_attachments().await.unwrap();
    assert_eq!(freed, [to_hex(&sha)]);
    let rows: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM attachment_video_sizes")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(rows, 0);
}
