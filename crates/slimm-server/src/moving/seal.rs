// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Sealing the files of a Space that came without encryption.

use std::path::Path;

use sqlx::Executor;

use super::MEDIA;
use crate::blob_rekey::{GROUP, GROUP_BYTES};
use crate::blob_seal_sweep::{
    PassOutcome, SweepSettings, SweepState, recorded_size, run_blob_seal_pass,
};
use crate::data_key::DataKey;
use crate::media::originals::{ORIGINAL_SUFFIX, SMALL_SUFFIX};
use crate::media::together::PlainBlob;
use crate::media::{Media, Sealing};
use crate::store::Store;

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
            match in_groups(&store, &media).await {
                Ok(()) => all(&store, &media).await,
                failed => failed,
            }
        }
        Err(error) => Err(error.into()),
    };
    store.close().await;
    let folded_in = pool.execute("PRAGMA journal_mode = DELETE").await;
    pool.close().await;
    sealed.and(folded_in.map(drop).map_err(Into::into))
}

/// Seals attachments many to a commit. What does not fit its row, and pictures, are left to [`all`].
async fn in_groups(store: &Store, media: &Media) -> anyhow::Result<()> {
    let mut group = Group::default();
    for (sha256, attachment, original) in store.unsealed_attachments(i64::MAX).await? {
        let is_small = store.is_stored_small(&sha256).await?;
        for is_original in [false, true] {
            let wanted = if is_original { original } else { attachment };
            let size = recorded_size(store, &sha256, is_original).await?;
            let (Some(size), Ok(sha256)) = (size.filter(|_| wanted), sha256.as_slice().try_into())
            else {
                continue;
            };
            group.bytes += size;
            group.blobs.push(PlainBlob {
                sha256,
                suffix: match (is_original, is_small) {
                    (true, _) => ORIGINAL_SUFFIX,
                    (false, true) => SMALL_SUFFIX,
                    (false, false) => "",
                },
                size,
            });
            if group.blobs.len() >= GROUP || group.bytes >= GROUP_BYTES {
                std::mem::take(&mut group).seal(store, media).await?;
            }
        }
    }
    group.seal(store, media).await
}

/// Its files are there twice until its commit.
#[derive(Default)]
struct Group {
    blobs: Vec<PlainBlob>,
    bytes: u64,
}

impl Group {
    async fn seal(self, store: &Store, media: &Media) -> anyhow::Result<()> {
        let sealed = media.seal_beside(self.blobs).await?;
        store.place_sealed_blobs(&sealed).await?;
        Ok(media.drop_plain(sealed).await?)
    }
}

pub(super) async fn all(store: &Store, media: &Media) -> anyhow::Result<()> {
    let settings = SweepSettings {
        bytes_per_sec: u64::MAX,
        backup_status_dir: None,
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
        // One that was damaged already must not get the name of what it was.
        let damaged = Sha256::digest([200; 1000]);
        store
            .store_attachment(&damaged, 1000, "text/plain", "a.txt", None)
            .await
            .unwrap();
        std::fs::write(files.join(to_hex(&damaged)), [201; 1000]).unwrap();
        store.close().await;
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
            assert!(media.read_attachment(&to_hex(&damaged)).await.is_err());
            store.close().await;
            pool.close().await;
        }
        assert_eq!(rows[0].len(), contents.len());
        assert_eq!(rows[0], rows[1]);
        std::fs::remove_dir_all(&folder).unwrap();
    }
}
