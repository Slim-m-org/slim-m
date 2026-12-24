// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Placing many small files. Syncing a directory takes as long for one new name as for fifty, and
//! every file placed on its own waits for a sync of its own.

use std::io;

use super::PreparedAttachment;
use super::blob_store::blocking;
use super::durable::{self, Settling};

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
