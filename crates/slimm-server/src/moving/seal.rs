// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Sealing the files of a Space that came without encryption.

use std::path::Path;

use sqlx::Executor;

use super::MEDIA;
use crate::blob_seal_sweep::{PassOutcome, SweepSettings, SweepState, run_blob_seal_pass};
use crate::data_key::DataKey;
use crate::media::{Media, Sealing};
use crate::store::Store;

/// Files sealed side by side while nobody is here yet.
const AT_ONCE: usize = 4;

/// Seals what lies in `folder` while its rows are still in the database at `ready`, which only this
/// host has: in that of the Space each row would wait for the other host. Done again after a stop.
pub(super) async fn ahead(folder: &Path, ready: &Path, key: &DataKey) -> anyhow::Result<()> {
    let pool = crate::db::moving::open_ready(ready, key).await?;
    // With a log each row costs one sync instead of several.
    pool.execute("PRAGMA journal_mode = WAL; PRAGMA synchronous = FULL")
        .await?;
    let store = Store::new(pool.clone()).with_data_key(key.clone());
    let sealing = Sealing::with_keys(store.blob_keys());
    sealing.set_enabled(true);
    let sealed = match Media::new(folder.join(MEDIA), u64::MAX) {
        Ok(media) => {
            let media = media.with_sealing(sealing).with_ledger(store.blob_ledger());
            all(&store, &media).await
        }
        Err(error) => Err(error.into()),
    };
    let folded_in = pool.execute("PRAGMA journal_mode = DELETE").await;
    pool.close().await;
    sealed.and(folded_in.map(drop).map_err(Into::into))
}

pub(super) async fn all(store: &Store, media: &Media) -> anyhow::Result<()> {
    let settings = SweepSettings {
        bytes_per_sec: 0,
        backup_status_dir: None,
        at_once: AT_ONCE,
    };
    let mut sweep = SweepState::default();
    loop {
        match run_blob_seal_pass(store, media, &settings, &mut sweep).await? {
            PassOutcome::Sealed { blobs, .. } if blobs > 0 => {}
            _ => return Ok(()),
        }
    }
}

#[cfg(test)]
mod tests {
    use sha2::{Digest, Sha256};

    use super::*;
    use crate::db::moving::{admit, open_ready, rehearse};
    use crate::media::to_hex;

    #[tokio::test]
    async fn what_came_plain_is_sealed_with_its_rows_and_a_second_time_changes_nothing() {
        let folder = std::env::temp_dir().join(format!("slimm-seal-{}", uuid::Uuid::now_v7()));
        let (files, ready) = (folder.join(MEDIA).join("attachments"), folder.join("ready"));
        std::fs::create_dir_all(&files).unwrap();
        let (came, key) = (folder.join("came"), DataKey::ephemeral());
        let config = crate::config::Config {
            database_path: came.to_str().unwrap().to_owned(),
            ..Default::default()
        };
        let pool = crate::db::open(&config).await.unwrap();
        let store = Store::new(pool.clone());
        let contents: Vec<Vec<u8>> = (0..150_u8).map(|n| vec![n; 1000]).collect();
        for bytes in &contents {
            let sha = Sha256::digest(bytes);
            store
                .store_attachment(&sha, 1000, "text/plain", "a.txt", None)
                .await
                .unwrap();
            std::fs::write(files.join(to_hex(&sha)), bytes).unwrap();
        }
        pool.close().await;
        admit(&came, None).await.unwrap();
        rehearse(&came, &ready, &key, true).await.unwrap();

        let mut rows = Vec::new();
        for _ in 0..2 {
            ahead(&folder, &ready, &key).await.unwrap();
            let pool = open_ready(&ready, &key).await.unwrap();
            let store = Store::new(pool.clone()).with_data_key(key.clone());
            rows.push(store.sealed_blobs().await.unwrap());
            let media = Media::new(folder.join(MEDIA), 1000).unwrap();
            let media = media.with_sealing(Sealing::with_keys(store.blob_keys()));
            for bytes in &contents {
                let hex = to_hex(&Sha256::digest(bytes));
                assert!(!files.join(&hex).exists());
                assert_eq!(&media.read_attachment(&hex).await.unwrap(), bytes);
            }
            pool.close().await;
        }
        assert_eq!(rows[0].len(), contents.len());
        assert_eq!(rows[0], rows[1]);
        std::fs::remove_dir_all(&folder).unwrap();
    }
}
