// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A sealed copy is hashed before the lock that serializes placing: a byte added to the file after
//! that is not in the recorded hash, while a hash taken under the lock would include it.

use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use sha2::{Digest, Sha256};

use super::*;
use crate::data_key::DataKey;
use crate::media::Media;

struct Rig {
    media: Media,
    recorded: Arc<Mutex<Vec<Placement>>>,
}

fn rig() -> Rig {
    let sealing = Sealing::with_keys(BlobKeys::derive(&DataKey::from_bytes([9u8; 32])));
    sealing.set_enabled(true);
    let recorded = Arc::new(Mutex::new(Vec::new()));
    let ledger = BlobLedger::new(
        {
            let recorded = recorded.clone();
            move |change| {
                if let LedgerChange::Placed { placement, .. } = change {
                    recorded.lock().unwrap().push(placement);
                }
                Box::pin(async { Ok(()) })
            }
        },
        |_, _| Box::pin(async { Ok(None) }),
    );
    Rig {
        media: Media::for_tests().with_sealing(sealing).with_ledger(ledger),
        recorded,
    }
}

impl Rig {
    fn files(&self) -> Vec<PathBuf> {
        std::fs::read_dir(self.media.volume_dir())
            .unwrap()
            .map(|entry| entry.unwrap().path())
            .collect()
    }

    /// The one temp file, once it holds the whole sealed form of `plain_len` bytes.
    async fn sealed_temp(&self, plain_len: u64) -> PathBuf {
        loop {
            let found = self.files().into_iter().find(|path| {
                let temp = path
                    .file_name()
                    .unwrap()
                    .to_str()
                    .unwrap()
                    .starts_with(".tmp-");
                temp && std::fs::metadata(path).is_ok_and(|m| m.len() == sealed_len(plain_len))
            });
            if let Some(path) = found {
                return path;
            }
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
    }

    fn recorded_hash(&self) -> [u8; 32] {
        let recorded = self.recorded.lock().unwrap();
        assert_eq!(recorded.len(), 1, "{recorded:?}");
        recorded[0].stored_sha256
    }
}

/// Adds a byte to `path` and returns the hash of what it held before.
fn hash_then_change(path: &Path) -> [u8; 32] {
    let mut bytes = std::fs::read(path).unwrap();
    let before = Sha256::digest(&bytes).into();
    bytes.push(0);
    std::fs::write(path, bytes).unwrap();
    before
}

#[tokio::test]
async fn a_streamed_upload_is_hashed_when_it_is_prepared() {
    let rig = rig();
    let body = futures_util::stream::iter([Ok::<_, io::Error>(b"hello".to_vec())]);
    let pending = rig.media.stream_attachment(body, 1024).await.unwrap();
    let prepared = pending.prepare().await.unwrap();
    let before = hash_then_change(&rig.sealed_temp(5).await);
    prepared.commit().await.unwrap();
    assert_eq!(rig.recorded_hash(), before);
}

#[tokio::test]
async fn sealing_a_stored_file_hashes_the_copy_before_it_waits_for_the_lock() {
    let rig = rig();
    let hex = crate::media::to_hex(&Sha256::digest(b"hello"));
    std::fs::write(rig.media.volume_dir().join(&hex), b"hello").unwrap();

    let placing = rig.media.blob_guard().await;
    let sealing = tokio::spawn({
        let (media, hex) = (rig.media.clone(), hex.clone());
        async move { media.seal_stored_blob(&hex, false).await }
    });
    let temp = rig.sealed_temp(5).await;
    // The five byte file is whole now; this leaves it time to be hashed up to the lock.
    tokio::time::sleep(Duration::from_millis(500)).await;
    let before = hash_then_change(&temp);
    drop(placing);

    assert_eq!(sealing.await.unwrap().unwrap(), Some(5));
    assert_eq!(rig.recorded_hash(), before);
}
