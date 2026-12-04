// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The sweep seals blobs stored before sealing was on, without a reader ever missing one, and
//! stands aside for uploads and for a backup target without room for the sealed copies.

use std::path::Path;

use sha2::{Digest, Sha256};
use slimm_server::blob_seal_sweep::{PassOutcome, SweepSettings, SweepState, run_blob_seal_pass};
use slimm_server::data_key::DataKey;
use slimm_server::media::sealed_blob::BlobKeys;
use slimm_server::media::{BlobLedger, Media, Sealing, to_hex};
use slimm_server::store::{KeptOriginal, Store};

use crate::support;

fn media(store: &Store) -> Media {
    let sealing = Sealing::with_keys(BlobKeys::derive(&DataKey::from_bytes([3u8; 32])));
    let recorder = store.clone();
    let ledger = BlobLedger::new(move |change| {
        let store = recorder.clone();
        Box::pin(async move { store.apply_ledger_change(change).await })
    });
    Media::for_tests().with_sealing(sealing).with_ledger(ledger)
}

fn settings(status_dir: Option<&Path>) -> SweepSettings {
    SweepSettings {
        bytes_per_sec: 0,
        backup_status_dir: status_dir.map(|dir| dir.display().to_string()),
    }
}

/// Stores `bytes` plain as an attachment with a row, as a server before sealing did.
async fn stored_plain(store: &Store, media: &Media, bytes: &[u8]) -> String {
    let sha = Sha256::digest(bytes).to_vec();
    let hex = to_hex(&sha);
    media.write_attachment(&hex, bytes.to_vec()).await.unwrap();
    store
        .store_attachment(
            &sha,
            bytes.len() as i64,
            "application/octet-stream",
            "f.bin",
            None,
        )
        .await
        .unwrap();
    hex
}

fn names(dir: &Path) -> Vec<String> {
    std::fs::read_dir(dir)
        .unwrap()
        .map(|entry| entry.unwrap().file_name().into_string().unwrap())
        .collect()
}

async fn sweep_until_done(store: &Store, media: &Media, settings: &SweepSettings) {
    let mut state = SweepState::default();
    for _ in 0..10 {
        let outcome = run_blob_seal_pass(store, media, settings, &mut state)
            .await
            .unwrap();
        if outcome == PassOutcome::Done {
            return;
        }
        assert!(matches!(outcome, PassOutcome::Sealed { .. }), "{outcome:?}");
    }
    panic!("the sweep never finished");
}

#[tokio::test]
async fn existing_blobs_are_sealed_newest_first_and_still_read_back() {
    let (store, _guard) = support::new_store("slimm-seal-sweep").await;
    let media = media(&store);
    let old = stored_plain(&store, &media, &vec![7u8; 300_000]).await;
    let photo = b"a photo stored before sealing".to_vec();
    let sha = Sha256::digest(&photo).to_vec();
    let hex = to_hex(&sha);
    media.write_attachment(&hex, photo.clone()).await.unwrap();
    media
        .write_original(&hex, b"its original".to_vec())
        .await
        .unwrap();
    let kept = KeptOriginal {
        size: 12,
        content_type: "image/jpeg".into(),
        filename: "o.jpg".into(),
    };
    store
        .store_attachment_with_original(
            &sha,
            photo.len() as i64,
            "image/jpeg",
            "p.jpg",
            None,
            &kept,
        )
        .await
        .unwrap();
    media
        .write_avatar("0190a000-0000-7000-8000-000000000001", b"face".to_vec())
        .await
        .unwrap();
    assert_eq!(
        run_blob_seal_pass(&store, &media, &settings(None), &mut SweepState::default())
            .await
            .unwrap(),
        PassOutcome::Off
    );

    media.sealing().set_enabled(true);
    sweep_until_done(&store, &media, &settings(None)).await;

    let on_disk = names(media.volume_dir());
    assert!(
        !on_disk.contains(&old) && !on_disk.contains(&hex),
        "{on_disk:?}"
    );
    assert!(on_disk.contains(&media.sealed_name(&hex).unwrap()));
    assert_eq!(store.sealed_blobs().await.unwrap().len(), 3);
    assert_eq!(
        media.read_attachment(&old).await.unwrap(),
        vec![7u8; 300_000]
    );
    assert_eq!(media.read_attachment(&hex).await.unwrap(), photo);
    let (_, original_len) = media.open_original(&hex).await.unwrap();
    assert_eq!(original_len, 12);
    assert_eq!(
        media
            .read_avatar("0190a000-0000-7000-8000-000000000001")
            .await
            .unwrap(),
        b"face"
    );
}

#[tokio::test]
async fn a_reader_looping_on_a_blob_while_it_is_sealed_never_misses_it() {
    let (store, _guard) = support::new_store("slimm-seal-sweep-reader").await;
    let media = media(&store);
    let bytes = vec![9u8; 2 * 1024 * 1024];
    let hex = stored_plain(&store, &media, &bytes).await;
    media.sealing().set_enabled(true);

    let reader = {
        let (media, hex, bytes) = (media.clone(), hex.clone(), bytes.clone());
        tokio::spawn(async move {
            let mut reads = 0;
            for _ in 0..400 {
                assert_eq!(media.read_attachment(&hex).await.unwrap(), bytes);
                reads += 1;
                tokio::task::yield_now().await;
            }
            reads
        })
    };
    sweep_until_done(&store, &media, &settings(None)).await;
    assert_eq!(reader.await.unwrap(), 400);
    assert!(!names(media.volume_dir()).contains(&hex));
}

#[tokio::test]
async fn the_sweep_waits_for_uploads_and_for_room_on_the_backup_target() {
    let (store, _guard) = support::new_store("slimm-seal-sweep-pause").await;
    let media = media(&store);
    let hex = stored_plain(&store, &media, &[1u8; 1000]).await;
    media.sealing().set_enabled(true);
    let mut state = SweepState::default();

    let upload = media.reserve(10);
    assert_eq!(
        run_blob_seal_pass(&store, &media, &settings(None), &mut state)
            .await
            .unwrap(),
        PassOutcome::PausedForUploads
    );
    drop(upload);

    let (status_dir, _dir_guard) = support::TestDirGuard::new("slimm-seal-sweep-status");
    std::fs::create_dir_all(&status_dir).unwrap();
    std::fs::write(
        status_dir.join("status.json"),
        r#"{"ok": true, "last_verified_at_ms": 1, "target_free_bytes": 500}"#,
    )
    .unwrap();
    assert_eq!(
        run_blob_seal_pass(&store, &media, &settings(Some(&status_dir)), &mut state)
            .await
            .unwrap(),
        PassOutcome::PausedForBackupRoom {
            free: 500,
            needed: 1000
        }
    );
    assert!(
        names(media.volume_dir()).contains(&hex),
        "nothing is sealed while paused"
    );
}

#[tokio::test]
async fn a_row_whose_file_is_gone_does_not_hold_the_sweep_up() {
    let (store, _guard) = support::new_store("slimm-seal-sweep-lost").await;
    let media = media(&store);
    let lost = [0xEEu8; 32];
    store
        .store_attachment(&lost, 5, "application/octet-stream", "gone.bin", None)
        .await
        .unwrap();
    let kept = stored_plain(&store, &media, b"still here").await;
    media.sealing().set_enabled(true);
    sweep_until_done(&store, &media, &settings(None)).await;
    assert!(!names(media.volume_dir()).contains(&kept));
}
