// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! An async writer that streams a blob to disk, sealing it as it goes when sealing is on.
//!
//! Shutting it down seals the final chunk, so a caller that hands it to anything ending in
//! `shutdown` (a `BufWriter` included) leaves a complete blob behind.

use std::io;
use std::path::Path;
use std::pin::Pin;
use std::task::{Context, Poll, ready};

use tokio::io::AsyncWrite;

use super::blob_store::{BlobName, Sealing};
use super::sealed_blob::Sealer;

pub struct BlobWriter {
    file: tokio::fs::File,
    sealer: Option<Sealer>,
    out: Vec<u8>,
    sent: usize,
}

impl BlobWriter {
    /// Creates `name` under `dir` in the format sealing calls for now, replacing what was there.
    pub fn create(dir: &Path, name: BlobName<'_>, sealing: &Sealing) -> io::Result<Self> {
        let keyed = sealing
            .sealing_keys()
            .and_then(|keys| Some((keys, name.keyed(keys)?)));
        let (path, sealer) = match keyed {
            Some((keys, keyed)) => (dir.join(keyed), Some(Sealer::new(keys))),
            None => (dir.join(name.plain()), None),
        };
        let file = std::fs::File::create(path)?;
        let out = sealer
            .as_ref()
            .map_or_else(Vec::new, |s| s.header().to_vec());
        Ok(Self {
            file: tokio::fs::File::from_std(file),
            sealer,
            out,
            sent: 0,
        })
    }

    /// Writes out whatever sealed bytes are waiting.
    fn poll_drain(&mut self, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        while self.sent < self.out.len() {
            let n = ready!(Pin::new(&mut self.file).poll_write(cx, &self.out[self.sent..]))?;
            if n == 0 {
                return Poll::Ready(Err(io::ErrorKind::WriteZero.into()));
            }
            self.sent += n;
        }
        self.out.clear();
        self.sent = 0;
        Poll::Ready(Ok(()))
    }
}

impl AsyncWrite for BlobWriter {
    fn poll_write(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        let this = self.get_mut();
        ready!(this.poll_drain(cx))?;
        match &mut this.sealer {
            None => Pin::new(&mut this.file).poll_write(cx, buf),
            Some(sealer) => {
                this.out = sealer.push(buf);
                Poll::Ready(Ok(buf.len()))
            }
        }
    }

    fn poll_flush(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        let this = self.get_mut();
        ready!(this.poll_drain(cx))?;
        Pin::new(&mut this.file).poll_flush(cx)
    }

    fn poll_shutdown(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        let this = self.get_mut();
        ready!(this.poll_drain(cx))?;
        if let Some(sealer) = this.sealer.take() {
            this.out = sealer.finish();
            ready!(this.poll_drain(cx))?;
        }
        Pin::new(&mut this.file).poll_shutdown(cx)
    }
}

#[cfg(test)]
mod tests {
    use tokio::io::AsyncWriteExt;

    use super::*;
    use crate::data_key::DataKey;
    use crate::media::Media;
    use crate::media::blob_store::open_sync;
    use crate::media::sealed_blob::{BlobKeys, CHUNK_BYTES};

    #[tokio::test]
    async fn a_written_blob_reads_back_in_either_format() {
        for on in [false, true] {
            let media = Media::for_tests();
            let sealing = Sealing::with_keys(BlobKeys::derive(&DataKey::from_bytes([2u8; 32])));
            sealing.set_enabled(on);
            let plain: Vec<u8> = (0..3 * CHUNK_BYTES + 5).map(|i| (i % 251) as u8).collect();
            let dir = media.attachments_dir.clone();
            let mut writer = BlobWriter::create(&dir, BlobName::Named("x.tar"), &sealing).unwrap();
            for piece in plain.chunks(4_000) {
                writer.write_all(piece).await.unwrap();
            }
            writer.shutdown().await.unwrap();

            let stored = std::fs::read_dir(&dir).unwrap().count();
            assert_eq!(stored, 1);
            let read = open_sync(&dir, BlobName::Named("x.tar"), &sealing).unwrap();
            assert_eq!(read.read_all().unwrap(), plain, "sealing {on}");
            assert_eq!(dir.join("x.tar.sealed").exists(), on);
        }
    }
}
