// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Placing many small files. Syncing a directory takes as long for one new name as for fifty, and
//! every file placed on its own waits for a sync of its own.

use std::io;

use futures_util::{StreamExt, TryStreamExt};

use super::blob_store::{BlobName, blocking, placement_at, remove_file};
use super::content_place::seal_file;
use super::durable::{self, Settling};
use super::originals::ORIGINAL_SUFFIX;
use super::{Media, PreparedAttachment, to_hex};
use crate::store::PlacedBlob;

/// Files sealed at once. Small ones wait for the disk most of the time.
const AT_ONCE: usize = 8;

/// A content blob stored plain, and the size its row records.
pub(crate) struct PlainBlob {
    pub(crate) sha256: [u8; 32],
    pub(crate) is_original: bool,
    pub(crate) size: u64,
}

impl PlainBlob {
    fn suffix(&self) -> &'static str {
        if self.is_original {
            ORIGINAL_SUFFIX
        } else {
            ""
        }
    }
}

impl Media {
    /// Seals blobs beside their plain copies while nobody else uses this store, and returns once all
    /// of them are on disk under their names. One that is gone or is not what its row says is left out.
    pub(crate) async fn seal_beside(&self, blobs: Vec<PlainBlob>) -> io::Result<Vec<PlacedBlob>> {
        let sealed = futures_util::stream::iter(blobs).map(|blob| self.seal_one_beside(blob));
        let sealed: Vec<Option<PlacedBlob>> =
            sealed.buffer_unordered(AT_ONCE).try_collect().await?;
        let dir = self.attachments_dir.clone();
        blocking(move || {
            durable::sync_dir(&dir);
            Ok(())
        })
        .await?;
        Ok(sealed.into_iter().flatten().collect())
    }

    async fn seal_one_beside(&self, blob: PlainBlob) -> io::Result<Option<PlacedBlob>> {
        let (hex, suffix) = (to_hex(&blob.sha256), blob.suffix());
        let Some(keys) = self.sealing.upload_keys() else {
            return Ok(None);
        };
        if !self.plain_agrees(&hex, suffix, blob.size).await? {
            return Ok(None);
        }
        let dir = self.attachments_dir.clone();
        blocking(move || {
            let sha256_hex = hex.as_str();
            let name = BlobName::Content { sha256_hex, suffix };
            let Some(keyed) = name.keyed(&keys) else {
                return Ok(None);
            };
            let Some((temp, _)) = seal_file(&dir.join(name.plain()), &dir, &keys)? else {
                return Ok(None);
            };
            let to = placement_at(&temp, keyed.clone())?;
            durable::name_only(&temp, &dir.join(keyed))?;
            let (sha256, suffix) = (blob.sha256, suffix.to_owned());
            Ok(Some(PlacedBlob { sha256, suffix, to }))
        })
        .await
    }

    /// Removes the plain copies of blobs whose sealed ones are recorded.
    pub(crate) async fn drop_plain(&self, sealed: Vec<PlacedBlob>) -> io::Result<()> {
        let dir = self.attachments_dir.clone();
        blocking(move || {
            sealed.iter().try_for_each(|blob| {
                let name = format!("{}{}", to_hex(&blob.sha256), blob.suffix);
                remove_file(&dir.join(name))
            })
        })
        .await
    }
}

/// Places files whose bytes are [synced](PreparedAttachment::sync), and returns once all their
/// names are on disk. The caller holds the blob guard until their rows are written.
pub async fn commit_together(files: Vec<PreparedAttachment>) -> io::Result<()> {
    let Some(dir) = files.first().map(|file| file.dir().to_path_buf()) else {
        return Ok(());
    };
    for file in files {
        file.settle(Settling::Together).await?;
    }
    blocking(move || {
        durable::sync_dir(&dir);
        Ok(())
    })
    .await
}

#[cfg(test)]
mod tests {
    use futures_util::stream;

    use super::*;
    use crate::media::Media;

    async fn prepared(media: &Media, bytes: &'static [u8]) -> PreparedAttachment {
        let body = stream::iter([Ok::<_, io::Error>(bytes)]);
        let pending = media.stream_attachment(body, 1024).await.ok().unwrap();
        let prepared = pending.prepare().await.unwrap();
        prepared.sync().await.unwrap();
        prepared
    }

    #[tokio::test]
    async fn every_file_is_there_once_and_a_torn_copy_is_whole_again() {
        let media = Media::for_tests();
        let (one, two): (&[u8], &[u8]) = (b"one file", b"another file");
        let mut names = Vec::new();
        for bytes in [one, two] {
            let body = stream::iter([Ok::<_, io::Error>(bytes)]);
            let pending = media.stream_attachment(body, 1024).await.ok().unwrap();
            names.push(pending.hex_id().to_owned());
            pending.abandon().await.unwrap();
        }
        let dir = media.volume_dir();
        std::fs::write(dir.join(&names[1]), &two[..4]).unwrap();
        let files = vec![
            prepared(&media, one).await,
            prepared(&media, two).await,
            prepared(&media, one).await,
        ];
        commit_together(files).await.unwrap();
        for (name, bytes) in names.iter().zip([one, two]) {
            assert_eq!(media.read_attachment(name).await.unwrap(), bytes);
        }
        assert_eq!(std::fs::read_dir(dir).unwrap().count(), 2);
    }
}
