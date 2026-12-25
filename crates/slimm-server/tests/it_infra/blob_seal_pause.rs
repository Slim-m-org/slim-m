// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The seal sweep waits for room on the backup target only while the backup's report is fresh,
//! and only for the media still stored plain, which the mirror would copy a second time.

use std::path::Path;

use serde_json::json;
use sha2::{Digest, Sha256};
use slimm_server::blob_seal_sweep::{PassOutcome, SweepSettings, SweepState, run_blob_seal_pass};
use slimm_server::data_key::DataKey;
use slimm_server::media::sealed_blob::BlobKeys;
use slimm_server::media::{Media, Sealing, to_hex};
use slimm_server::store::Store;

use crate::support;

fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64
}

fn media(store: &Store) -> Media {
    let sealing = Sealing::with_keys(BlobKeys::derive(&DataKey::from_bytes([5u8; 32])));
    Media::for_tests()
        .with_sealing(sealing)
        .with_ledger(store.blob_ledger())
}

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

fn report(dir: &Path, finished_at_ms: i64, free: i64) -> SweepSettings {
    let status = json!({
        "ok": true,
        "finished_at_ms": finished_at_ms,
        "last_verified_at_ms": finished_at_ms,
        "target_free_bytes": free,
    });
    std::fs::write(dir.join("status.json"), status.to_string()).unwrap();
    SweepSettings {
        bytes_per_sec: 0,
        backup_status_dir: Some(dir.display().to_string()),
        at_once: 1,
    }
}

async fn pass(store: &Store, media: &Media, settings: &SweepSettings) -> PassOutcome {
    run_blob_seal_pass(store, media, settings, &mut SweepState::default())
        .await
        .unwrap()
}

#[tokio::test]
async fn a_report_from_a_backup_that_stopped_running_no_longer_holds_sealing_back() {
    let (store, _guard) = support::new_store("slimm-seal-pause-stale").await;
    let media = media(&store);
    stored_plain(&store, &media, &[1u8; 1000]).await;
    media.sealing().set_enabled(true);
    let (dir, _dir_guard) = support::TestDirGuard::new("slimm-seal-pause-stale-status");
    std::fs::create_dir_all(&dir).unwrap();

    let stale = report(&dir, 1_000, 500);

    assert!(
        matches!(
            pass(&store, &media, &stale).await,
            PassOutcome::Sealed { blobs: 1, .. }
        ),
        "a status written long ago says nothing about the backup disk today"
    );
}

#[tokio::test]
async fn only_media_still_stored_plain_needs_room_on_the_backup_target() {
    let (store, _guard) = support::new_store("slimm-seal-pause-needed").await;
    let media = media(&store);
    stored_plain(&store, &media, &[2u8; 5000]).await;
    media.sealing().set_enabled(true);
    let no_backup = SweepSettings {
        bytes_per_sec: 0,
        backup_status_dir: None,
        at_once: 1,
    };
    assert!(matches!(
        pass(&store, &media, &no_backup).await,
        PassOutcome::Sealed { blobs: 1, .. }
    ));
    media.sealing().set_enabled(false);
    stored_plain(&store, &media, &[3u8; 1000]).await;
    media.sealing().set_enabled(true);
    let (dir, _dir_guard) = support::TestDirGuard::new("slimm-seal-pause-needed-status");
    std::fs::create_dir_all(&dir).unwrap();

    let short = report(&dir, now_ms(), 500);
    assert_eq!(
        pass(&store, &media, &short).await,
        PassOutcome::PausedForBackupRoom {
            free: 500,
            needed: 1000
        }
    );

    let roomy = report(&dir, now_ms(), 2000);
    assert!(
        matches!(
            pass(&store, &media, &roomy).await,
            PassOutcome::Sealed { blobs: 1, .. }
        ),
        "the sealed blob is mirrored already, so only the plain one needs room"
    );
}
