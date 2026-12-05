// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Every sealed content blob has a `sealed_blobs` row naming its file, size and ciphertext
//! sha256, so the backup finds it without the key; the row goes with the file.

use futures_util::stream;
use sha2::{Digest, Sha256};
use slimm_server::data_key::DataKey;
use slimm_server::media::sealed_blob::BlobKeys;
use slimm_server::media::{Media, Sealing, to_hex};
use slimm_server::store::Store;

use crate::support;

fn sealed(store: &Store) -> Media {
    let sealing = Sealing::with_keys(BlobKeys::derive(&DataKey::from_bytes([4u8; 32])));
    sealing.set_enabled(true);
    Media::for_tests()
        .with_sealing(sealing)
        .with_ledger(store.blob_ledger())
}

async fn row(pool: &sqlx::SqlitePool, sha: &[u8], suffix: &str) -> Option<(String, i64, Vec<u8>)> {
    sqlx::query_as("SELECT stored_name, stored_size, stored_sha256 FROM sealed_blobs WHERE sha256 = ? AND suffix = ?")
        .bind(sha)
        .bind(suffix)
        .fetch_optional(pool)
        .await
        .unwrap()
}

fn on_disk(media: &Media, name: &str) -> Vec<u8> {
    std::fs::read(media.volume_dir().join(name)).unwrap()
}

#[tokio::test]
async fn a_streamed_upload_and_a_kept_original_are_recorded_and_released() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-sealed-ledger-stream").await;
    let media = sealed(&store);
    let plain = b"bytes the backup must find without the key".to_vec();
    let sha = Sha256::digest(&plain).to_vec();
    let pending = media
        .stream_attachment(
            stream::iter(vec![Ok::<_, std::io::Error>(plain.clone())]),
            1 << 20,
        )
        .await
        .unwrap();
    let hex = pending.hex_id().to_owned();
    pending.commit().await.unwrap();

    let (name, size, digest) = row(&pool, &sha, "").await.expect("a row for the upload");
    assert_eq!(Some(name.clone()), media.sealed_name(&hex));
    let stored = on_disk(&media, &name);
    assert_eq!(size as usize, stored.len());
    assert_eq!(digest, Sha256::digest(&stored).to_vec());

    media
        .write_original(&hex, b"the original".to_vec())
        .await
        .unwrap();
    let (original, _, _) = row(&pool, &sha, ".orig")
        .await
        .expect("a row for the original");
    assert!(original.ends_with(".orig") && !original.contains(&hex));

    media.delete_attachment(&hex).await.unwrap();
    assert!(row(&pool, &sha, "").await.is_none());
    assert!(row(&pool, &sha, ".orig").await.is_none());
}

/// An intact sealed copy is kept by a plain write (see `sealed_blob_dedupe`); a damaged one is
/// replaced, its row going with it.
#[tokio::test]
async fn rewriting_a_damaged_sealed_blob_plain_drops_its_row_and_file() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-sealed-ledger-plain").await;
    let media = sealed(&store);
    let hex = to_hex(&[0x5Au8; 32]);
    media.write_attachment(&hex, b"one".to_vec()).await.unwrap();
    let (name, _, _) = row(&pool, &[0x5A; 32], "").await.expect("a row");
    let path = media.volume_dir().join(&name);
    let mut damaged = std::fs::read(&path).unwrap();
    damaged[50] ^= 1;
    std::fs::write(&path, damaged).unwrap();

    media.sealing().set_enabled(false);
    media.write_attachment(&hex, b"one".to_vec()).await.unwrap();
    assert!(row(&pool, &[0x5A; 32], "").await.is_none());
    assert!(!path.exists());
    assert_eq!(on_disk(&media, &hex), b"one");
}

#[tokio::test]
async fn removing_a_leaked_sealed_file_by_name_drops_its_row() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-sealed-ledger-scan").await;
    let media = sealed(&store);
    let hex = to_hex(&[0x6Bu8; 32]);
    media
        .write_attachment(&hex, b"leaked".to_vec())
        .await
        .unwrap();
    let name = media.sealed_name(&hex).unwrap();
    media.remove_attachment_file(&name).await.unwrap();
    assert!(row(&pool, &[0x6B; 32], "").await.is_none());
}

/// Review finding 2: sealed blobs count as sealed secrets, so a missing or different key stops
/// the start instead of a fresh key quietly stranding every sealed attachment.
#[tokio::test]
async fn a_different_key_fails_the_probe_once_a_blob_is_sealed() {
    use slimm_server::data_key::source::Probe;
    let (store, _pool, _guard) = support::new_store_with_pool("slimm-sealed-ledger-probe").await;
    assert!(!store.has_sealed_secrets().await.unwrap());
    let media = sealed(&store);
    media
        .write_attachment(&to_hex(&[0x7Cu8; 32]), b"x".to_vec())
        .await
        .unwrap();

    assert!(store.has_sealed_secrets().await.unwrap());
    let right = store
        .probe_sealed_rows(&DataKey::from_bytes([4u8; 32]))
        .await
        .unwrap();
    let wrong = store
        .probe_sealed_rows(&DataKey::from_bytes([9u8; 32]))
        .await
        .unwrap();
    assert_eq!((right, wrong), (Probe::Opens, Probe::Fails));
}
