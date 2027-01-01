// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The smaller file that took the place of an attachment as it was sent (decision 0180).

use std::io;

use futures_util::stream;
use tokio::sync::OwnedSemaphorePermit;

use super::blob_store::blocking;
use super::content_place::ContentKind;
use super::originals::SMALL_SUFFIX;
use super::{Media, OwnedName, PendingAttachment, PreparedAttachment, StreamError};

impl Media {
    /// Has one picture made smaller at a time, whoever asks.
    pub(crate) async fn shrinking_turn(&self) -> tokio::sync::OwnedMutexGuard<()> {
        self.shrinking.clone().lock_owned().await
    }

    /// Room for `estimate` bytes, only while nothing else holds or waits for it.
    pub(crate) fn admit_spare_memory(&self, estimate: u64) -> Option<OwnedSemaphorePermit> {
        self.memory.admit_spare(estimate)
    }

    /// `bytes` on disk under a temporary name, as they will be read back.
    pub(crate) async fn hold_small(&self, bytes: Vec<u8>) -> io::Result<PendingAttachment> {
        let len = bytes.len() as u64;
        let body = stream::iter([Ok::<_, io::Error>(bytes)]);
        match self.stream_attachment(body, len).await {
            Ok(pending) => Ok(pending),
            Err(StreamError::Io(err)) => Err(err),
            Err(StreamError::TooLarge | StreamError::Body) => {
                Err(io::Error::other("a small file was cut short"))
            }
        }
    }

    /// Removes a smaller file of `sha256_hex` that no row names: a leftover, maybe of other
    /// settings, which would pass for the new one. The caller holds the blob guard.
    pub(crate) async fn clear_small(&self, sha256_hex: &str) -> io::Result<()> {
        match self.has_small(sha256_hex).await? {
            true => {
                self.remove_attachment_blob(sha256_hex, ContentKind::Small)
                    .await
            }
            false => Ok(()),
        }
    }

    async fn has_small(&self, sha256_hex: &str) -> io::Result<bool> {
        let name = OwnedName::content(sha256_hex, SMALL_SUFFIX);
        let recorded = match super::from_hex(sha256_hex) {
            Some(sha256) => {
                self.ledger
                    .recorded(sha256, SMALL_SUFFIX.to_owned())
                    .await?
            }
            None => None,
        };
        if recorded.is_some() {
            return Ok(true);
        }
        let keyed = self
            .sealing
            .keys()
            .and_then(|keys| name.borrow().keyed(keys));
        let names = [Some(name.borrow().plain()), keyed];
        let paths = names.map(|name| name.map(|name| self.attachments_dir.join(name)));
        blocking(move || Ok(paths.iter().flatten().any(|path| path.exists()))).await
    }

    /// Gives a held file its place as the smaller one of `sha256_hex`, whose row does not name one
    /// yet. The caller holds the blob guard.
    pub(crate) async fn place_small(
        &self,
        sha256_hex: &str,
        small: PreparedAttachment,
    ) -> io::Result<()> {
        self.clear_small(sha256_hex).await?;
        small.commit().await
    }

    /// Removes what the smaller file of `sha256_hex` took the place of, once its row says so.
    pub(crate) async fn remove_replaced(&self, sha256_hex: &str) -> io::Result<()> {
        for kind in [ContentKind::Original, ContentKind::Attachment] {
            self.remove_attachment_blob(sha256_hex, kind).await?;
        }
        Ok(())
    }
}

impl PendingAttachment {
    /// Ready to become the smaller file of attachment `sha256_hex`, with its bytes on disk.
    pub(crate) async fn ready_as_small_of(
        self,
        sha256_hex: &str,
    ) -> io::Result<PreparedAttachment> {
        let prepared = self.prepare_as_small_of(sha256_hex).await?;
        prepared.sync().await?;
        Ok(prepared)
    }
}
