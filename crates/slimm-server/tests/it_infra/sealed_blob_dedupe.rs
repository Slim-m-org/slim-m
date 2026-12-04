// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Writing content that is already stored sealed keeps the stored file while it still holds the
//! content, so its salt and its ledger row stay what every backup recorded. A damaged file is
//! replaced, and a write that does not seal never leaves plaintext beside a sealed copy.

use futures_util::stream;
use sha2::{Digest, Sha256};
use slimm_server::data_key::DataKey;
use slimm_server::media::sealed_blob::BlobKeys;
use slimm_server::media::{BlobLedger, Media, Sealing, to_hex};
use slimm_server::store::Store;

use crate::support;

fn sealing(seed: u8) -> Sealing {
    let sealing = Sealing::with_keys(BlobKeys::derive(&DataKey::from_bytes([seed; 32])));
    sealing.set_enabled(true);
    sealing
}

fn ledger(store: &Store) -> BlobLedger {
    store.blob_ledger()
}

/// Several chunks of plaintext, so damage can land in the middle of the sealed file.
fn content() -> (Vec<u8>, String) {
    let bytes: Vec<u8> = (0..200_000u32).map(|i| (i * 7 % 251) as u8).collect();
    let hex = to_hex(&Sha256::digest(&bytes));
    (bytes, hex)
}

type Row = (String, i64, Vec<u8>);

async fn row(pool: &sqlx::SqlitePool, hex: &str, suffix: &str) -> Option<Row> {
    let sha = slimm_server::media::from_hex(hex).unwrap();
    sqlx::query_as("SELECT stored_name, stored_size, stored_sha256 FROM sealed_blobs WHERE sha256 = ? AND suffix = ?")
        .bind(sha)
        .bind(suffix)
        .fetch_optional(pool)
        .await
        .unwrap()
}

fn file(media: &Media, name: &str) -> Vec<u8> {
    std::fs::read(media.volume_dir().join(name)).unwrap()
}

fn files(media: &Media) -> Vec<String> {
    let mut names: Vec<String> = std::fs::read_dir(media.volume_dir())
        .unwrap()
        .map(|entry| entry.unwrap().file_name().into_string().unwrap())
        .collect();
    names.sort();
    names
}

async fn stream_in(media: &Media, bytes: &[u8]) {
    let pending = media
        .stream_attachment(
            stream::iter(vec![Ok::<_, std::io::Error>(bytes.to_vec())]),
            1 << 22,
        )
        .await
        .unwrap();
    pending.commit().await.unwrap();
}

/// Flips one byte in the middle of the sealed file, keeping its length.
fn damage(media: &Media, name: &str) {
    let path = media.volume_dir().join(name);
    let mut bytes = std::fs::read(&path).unwrap();
    let middle = bytes.len() / 2;
    bytes[middle] ^= 0x40;
    std::fs::write(&path, bytes).unwrap();
}

async fn assert_recorded(pool: &sqlx::SqlitePool, media: &Media, hex: &str) {
    let (name, size, digest) = row(pool, hex, "").await.expect("a row");
    let stored = file(media, &name);
    assert_eq!(size as usize, stored.len());
    assert_eq!(
        digest,
        Sha256::digest(&stored).to_vec(),
        "the row vouches for the file"
    );
}

/// C22: a second write of the same content kept no new salt, so a backup's copy stays valid.
#[tokio::test]
async fn writing_stored_content_again_keeps_its_sealed_file_and_row() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-dedupe-rewrite").await;
    let media = Media::for_tests()
        .with_sealing(sealing(4))
        .with_ledger(ledger(&store));
    let (bytes, hex) = content();
    media.write_attachment(&hex, bytes.clone()).await.unwrap();
    media
        .write_original(&hex, b"the first original".to_vec())
        .await
        .unwrap();
    let name = media.sealed_name(&hex).unwrap();
    let (stored, recorded) = (file(&media, &name), row(&pool, &hex, "").await);
    let original = row(&pool, &hex, ".orig")
        .await
        .expect("a row for the original");
    let kept = file(&media, &original.0);

    media.write_attachment(&hex, bytes.clone()).await.unwrap();
    stream_in(&media, &bytes).await;
    media
        .write_original(&hex, b"a later original".to_vec())
        .await
        .unwrap();

    assert_eq!(file(&media, &name), stored, "the sealed file was rewritten");
    assert_eq!(row(&pool, &hex, "").await, recorded);
    assert_eq!(
        file(&media, &original.0),
        kept,
        "the first kept original stays"
    );
    assert_eq!(row(&pool, &hex, ".orig").await, Some(original));
}

/// C16: a same-length damaged file is replaced by a re-upload, and the row records the new file.
#[tokio::test]
async fn a_damaged_sealed_file_is_replaced_by_a_rewrite_and_reads_again() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-dedupe-heal").await;
    let media = Media::for_tests()
        .with_sealing(sealing(4))
        .with_ledger(ledger(&store));
    let (bytes, hex) = content();
    media.write_attachment(&hex, bytes.clone()).await.unwrap();
    let name = media.sealed_name(&hex).unwrap();

    damage(&media, &name);
    stream_in(&media, &bytes).await;
    assert_eq!(media.read_attachment(&hex).await.unwrap(), bytes);
    assert_recorded(&pool, &media, &hex).await;

    damage(&media, &name);
    media.write_attachment(&hex, bytes.clone()).await.unwrap();
    assert_eq!(media.read_attachment(&hex).await.unwrap(), bytes);
    assert_recorded(&pool, &media, &hex).await;
}

/// C24: a kill between the rename and the ledger write left a good file under a stale row; the
/// next write re-derives the row instead of sealing the file again.
#[tokio::test]
async fn a_row_left_stale_by_a_crash_is_rederived_without_rewriting_the_file() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-dedupe-stale").await;
    let media = Media::for_tests()
        .with_sealing(sealing(4))
        .with_ledger(ledger(&store));
    let (bytes, hex) = content();
    media.write_attachment(&hex, bytes.clone()).await.unwrap();
    let name = media.sealed_name(&hex).unwrap();
    let stored = file(&media, &name);
    sqlx::query("UPDATE sealed_blobs SET stored_sha256 = zeroblob(32)")
        .execute(&pool)
        .await
        .unwrap();

    media.write_attachment(&hex, bytes).await.unwrap();

    assert_eq!(file(&media, &name), stored, "the file was sealed again");
    assert_recorded(&pool, &media, &hex).await;
}

/// C24: the row of a file being replaced is written before the rename, so a crash between them
/// (here a ledger that fails) leaves the row over the damaged file, never over a file that opens.
#[tokio::test]
async fn a_replacement_whose_row_cannot_be_written_leaves_the_old_file() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-dedupe-order").await;
    let media = Media::for_tests()
        .with_sealing(sealing(4))
        .with_ledger(ledger(&store));
    let (bytes, hex) = content();
    media.write_attachment(&hex, bytes.clone()).await.unwrap();
    let name = media.sealed_name(&hex).unwrap();
    damage(&media, &name);
    let (damaged, recorded) = (file(&media, &name), row(&pool, &hex, "").await);
    let reader = store.clone();
    let failing = BlobLedger::new(
        |_| Box::pin(async { anyhow::bail!("the database went away") }),
        move |sha256, suffix| {
            let store = reader.clone();
            Box::pin(async move { store.sealed_blob_row(&sha256, &suffix).await })
        },
    );
    let crashing = media.clone().with_ledger(failing);

    assert!(
        crashing
            .write_attachment(&hex, bytes.clone())
            .await
            .is_err()
    );
    assert_eq!(file(&media, &name), damaged);
    assert_eq!(row(&pool, &hex, "").await, recorded);
    assert_eq!(files(&media), [name], "the fresh copy was not left behind");

    media.write_attachment(&hex, bytes.clone()).await.unwrap();
    assert_eq!(media.read_attachment(&hex).await.unwrap(), bytes);
    assert_recorded(&pool, &media, &hex).await;
}

/// C4, C9, C13: with sealing waiting or no keys at all, a write of content that is sealed already
/// writes no plaintext copy and leaves the sealed file and its row alone.
#[tokio::test]
async fn a_write_that_does_not_seal_leaves_no_plaintext_beside_a_sealed_copy() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-dedupe-plain").await;
    let media = Media::for_tests()
        .with_sealing(sealing(4))
        .with_ledger(ledger(&store));
    let (bytes, hex) = content();
    media.write_attachment(&hex, bytes.clone()).await.unwrap();
    let (before, recorded) = (files(&media), row(&pool, &hex, "").await);
    let name = media.sealed_name(&hex).unwrap();
    let stored = file(&media, &name);

    media.sealing().set_enabled(false);
    media.write_attachment(&hex, bytes.clone()).await.unwrap();
    stream_in(&media, &bytes).await;
    let keyless = media.clone().with_sealing(Sealing::default());
    keyless.write_attachment(&hex, bytes.clone()).await.unwrap();
    stream_in(&keyless, &bytes).await;

    assert_eq!(files(&media), before, "a plaintext twin was written");
    assert_eq!(file(&media, &name), stored);
    assert_eq!(row(&pool, &hex, "").await, recorded);
    assert_eq!(media.read_attachment(&hex).await.unwrap(), bytes);
}

/// C1: a write under another data key neither re-points the row away from the file the real key
/// opens nor adds a copy the real key cannot open.
#[tokio::test]
async fn a_write_under_another_key_leaves_the_recorded_copy_and_its_row() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-dedupe-rekeyed").await;
    let media = Media::for_tests()
        .with_sealing(sealing(4))
        .with_ledger(ledger(&store));
    let (bytes, hex) = content();
    media.write_attachment(&hex, bytes.clone()).await.unwrap();
    let (before, recorded) = (files(&media), row(&pool, &hex, "").await);

    let rekeyed = media.clone().with_sealing(sealing(9));
    rekeyed.write_attachment(&hex, bytes.clone()).await.unwrap();
    stream_in(&rekeyed, &bytes).await;

    assert_eq!(files(&media), before);
    assert_eq!(row(&pool, &hex, "").await, recorded);
    assert_eq!(media.read_attachment(&hex).await.unwrap(), bytes);
}

/// C1 part 3: the ledger itself never re-points a row at another file.
#[tokio::test]
async fn the_ledger_refuses_to_repoint_a_row_at_another_file() {
    use slimm_server::media::{LedgerChange, Placement};
    let (store, pool, _guard) = support::new_store_with_pool("slimm-dedupe-repoint").await;
    let hex = to_hex(&[0x3Cu8; 32]);
    let placed = |name: &str, digest: u8| LedgerChange::Placed {
        sha256: vec![0x3C; 32],
        suffix: String::new(),
        placement: Placement {
            stored_name: name.to_owned(),
            stored_size: 64,
            stored_sha256: [digest; 32],
        },
    };
    store.apply_ledger_change(placed("first", 1)).await.unwrap();
    store.apply_ledger_change(placed("first", 2)).await.unwrap();

    assert!(
        store
            .apply_ledger_change(placed("second", 3))
            .await
            .is_err()
    );
    assert_eq!(
        row(&pool, &hex, "").await,
        Some(("first".to_owned(), 64, vec![2; 32]))
    );
}
