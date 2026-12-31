// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Streaming an uploaded attachment to disk without buffering it whole.
//!
//! [`super::Media::write_attachment`] takes a `Vec` the caller already holds;
//! this path takes a byte stream and writes it to a temp file as it arrives,
//! folding each chunk into a running sha256 and refusing once the total passes
//! the caller's ceiling. A 1 GiB upload therefore costs a bounded amount of
//! memory rather than the whole file plus a copy. The temp file is placed at
//! its content-hash path only when the caller [`commit`](PendingAttachment::commit)s
//! it, so the type sniff and the deployment-ceiling check still run first.

use std::io;
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::Arc;

use axum::body::Bytes;
use futures_util::{Stream, StreamExt};
use sha2::{Digest, Sha256};
use tokio::io::AsyncWriteExt;
use uuid::Uuid;

use super::blob_ledger::BlobLedger;
use super::blob_store::{Sealing, UploadedFile};
use super::content_place::{ContentKind, ContentTarget, Prepared, place_prepared, prepare_temp};
use super::durable::Name;
use super::durable::Settling;
use super::sealed_blob::{BlobKeys, Sealer};
use super::{remove, to_hex};

/// Leading bytes [`stream_attachment`] captures for the caller to sniff the
/// content type from. Every magic-number type in [`super::content_type`]
/// decides on bytes at the very start, and the webm doctype scan reads at most
/// 256, so this covers every allowlisted signature. The `text/plain` fallback
/// is the one type whose real check scans the whole file; on a streamed upload
/// it is decided from this prefix instead, which only changes the verdict for a
/// file whose bytes stop being valid text past this point - and such a file is
/// served as a forced download either way, so nothing that could render inline
/// is admitted that was not before.
const SNIFF_PREFIX_BYTES: usize = 512;

/// Why [`stream_attachment`] stopped before it could hand back a stored upload.
/// The HTTP layer maps each to a distinct status so a caller can tell "your
/// file is too big" from "we could not read it" from a server fault.
#[derive(Debug)]
pub enum StreamError {
    /// The body passed `max_bytes` mid-stream and was abandoned.
    TooLarge,
    /// The client's upload stream errored or was cut short before it ended.
    Body,
    /// Writing or flushing the temp file failed.
    Io(io::Error),
}

/// A streamed upload written to a temp file but not yet placed at its
/// content-hash path. Sniff [`sniff_prefix`](Self::sniff_prefix) to decide the
/// content type, then [`commit`](Self::commit) or [`abandon`](Self::abandon)
/// it. See [`super::Media::stream_attachment`].
pub struct PendingAttachment {
    dir: PathBuf,
    keys: Option<Arc<BlobKeys>>,
    ledger: BlobLedger,
    temp_path: PathBuf,
    hex_id: String,
    size: u64,
    sniff_prefix: Vec<u8>,
    committed: bool,
}

impl PendingAttachment {
    /// The lowercase hex sha256 of the streamed bytes: their content id, and
    /// where [`commit`](Self::commit) will place them.
    pub fn hex_id(&self) -> &str {
        &self.hex_id
    }

    pub fn size(&self) -> u64 {
        self.size
    }

    /// The captured leading bytes, for the caller to sniff the content type.
    pub fn sniff_prefix(&self) -> &[u8] {
        &self.sniff_prefix
    }

    /// The streamed bytes as they wait to be committed or abandoned.
    pub fn received(&self) -> UploadedFile {
        UploadedFile::new(self.temp_path.clone(), self.keys.clone())
    }

    /// [`prepare`](Self::prepare) and [`commit`](PreparedAttachment::commit) in one step, for a
    /// caller that holds no lock over it.
    pub async fn commit(self) -> io::Result<()> {
        self.prepare().await?.commit().await
    }

    /// Hashes the streamed file, which a large one makes slow, so that a caller holding the blob
    /// guard for the [`commit`](PreparedAttachment::commit) does not hold it for the hash too.
    pub async fn prepare(self) -> io::Result<PreparedAttachment> {
        let hex = self.hex_id.clone();
        self.prepare_as(&hex, ContentKind::Attachment, Name::Content)
            .await
    }

    /// [`prepare`](Self::prepare) as the kept original of attachment `sha256_hex`, a name several
    /// uploads can map to, where a file already there stays.
    pub async fn prepare_as_original_of(self, sha256_hex: &str) -> io::Result<PreparedAttachment> {
        self.prepare_as(sha256_hex, ContentKind::Original, Name::Shared)
            .await
    }

    /// [`prepare`](Self::prepare) as the smaller file that takes the place of attachment `sha256_hex`.
    pub(super) async fn prepare_as_small_of(
        self,
        sha256_hex: &str,
    ) -> io::Result<PreparedAttachment> {
        self.prepare_as(sha256_hex, ContentKind::Small, Name::Content)
            .await
    }

    async fn prepare_as(
        self,
        sha256_hex: &str,
        content: ContentKind,
        kind: Name,
    ) -> io::Result<PreparedAttachment> {
        let target = ContentTarget {
            dir: self.dir.clone(),
            sha256_hex,
            kind: content,
        };
        let copy = prepare_temp(
            self.temp_path.clone(),
            &target,
            self.keys.as_deref(),
            (kind, self.size),
        )
        .await?;
        Ok(PreparedAttachment {
            pending: self,
            copy,
        })
    }

    /// Removes the temp file without storing it, for a caller refusing the
    /// upload after streaming it (an unsupported type, or no room left).
    pub async fn abandon(mut self) -> io::Result<()> {
        self.committed = true;
        remove(std::mem::take(&mut self.temp_path)).await
    }
}

/// A [`PendingAttachment`] checked and hashed, so only its placing is left.
pub struct PreparedAttachment {
    pending: PendingAttachment,
    copy: Prepared,
}

impl PreparedAttachment {
    /// Places the streamed bytes at their content-hash path, or drops the temp
    /// file when those exact bytes are already stored - content addressing
    /// means an identical upload is one stored copy, not a second. Atomic
    /// within the attachments directory (a same-directory rename), the same
    /// guarantee `write_atomic` relies on.
    ///
    /// Only a successful placing marks the upload committed, so [`Drop`] takes
    /// the temp file away after a failed one (full disk, permissions).
    pub async fn commit(self) -> io::Result<()> {
        self.settle(Settling::Alone).await
    }

    pub(super) async fn settle(self, settling: Settling) -> io::Result<()> {
        let Self { mut pending, copy } = self;
        place_prepared(copy, settling, &pending.ledger).await?;
        pending.committed = true;
        Ok(())
    }

    /// Has the bytes on disk ahead of [`super::together::commit_together`], which waits for nothing but names.
    pub async fn sync(&self) -> io::Result<()> {
        self.copy.sync().await
    }

    pub(super) fn dir(&self) -> &Path {
        &self.pending.dir
    }

    /// Removes the temp file without storing it, as [`PendingAttachment::abandon`] does.
    pub async fn abandon(self) -> io::Result<()> {
        self.pending.abandon().await
    }
}

/// A backstop for the early-return and panic paths that never reach
/// [`commit`](PendingAttachment::commit) or [`abandon`](PendingAttachment::abandon):
/// a dropped-uncommitted upload must not leave its temp file behind.
/// Best-effort and synchronous because `Drop` cannot await; it is a single
/// unlink on a path this process just created.
impl Drop for PendingAttachment {
    fn drop(&mut self) {
        if !self.committed && !self.temp_path.as_os_str().is_empty() {
            let _ = std::fs::remove_file(&self.temp_path);
        }
    }
}

/// A body whose own type is forgotten, so that all callers share one copy of the machine code.
pub(super) type Body<'a> = Pin<&'a mut (dyn Stream<Item = Result<Bytes, ()>> + Send)>;

/// Streams `body` into a temp file under `attachments_dir`, returning a
/// [`PendingAttachment`] the caller commits or abandons. A failed stream
/// removes the temp file, so nothing is left on disk to reclaim.
pub(super) async fn stream_attachment(
    attachments_dir: &Path,
    sealing: &Sealing,
    ledger: &BlobLedger,
    body: Body<'_>,
    max_bytes: u64,
) -> Result<PendingAttachment, StreamError> {
    let temp_path = attachments_dir.join(format!(".tmp-{}", Uuid::now_v7()));
    // A cancelled request drops this future mid-stream, skipping the Err arm below.
    let mut cleanup = TempCleanup(Some(temp_path.clone()));
    let keys = sealing.upload_keys();
    let streamed = stream_to_temp(body, max_bytes, &temp_path, keys.as_deref()).await;
    cleanup.0 = None;
    match streamed {
        Ok((hex_id, size, sniff_prefix)) => Ok(PendingAttachment {
            dir: attachments_dir.to_path_buf(),
            keys,
            ledger: ledger.clone(),
            temp_path,
            hex_id,
            size,
            sniff_prefix,
            committed: false,
        }),
        Err(err) => {
            let _ = remove(temp_path).await;
            Err(err)
        }
    }
}

/// Removes a temp file when dropped while still holding its path.
struct TempCleanup(Option<PathBuf>);

impl Drop for TempCleanup {
    fn drop(&mut self) {
        if let Some(path) = self.0.take() {
            let _ = std::fs::remove_file(path);
        }
    }
}

/// Consumes `body`, writing every chunk to `temp_path` while folding it into a
/// running sha256 and refusing once the total passes `max_bytes`. Returns the
/// hex id, the byte count, and the captured sniff prefix; the temp file is the
/// caller's to place or remove.
async fn stream_to_temp(
    mut body: Body<'_>,
    max_bytes: u64,
    temp_path: &Path,
    keys: Option<&BlobKeys>,
) -> Result<(String, u64, Vec<u8>), StreamError> {
    let mut file = tokio::fs::File::create(temp_path)
        .await
        .map_err(StreamError::Io)?;
    let mut sealer = keys.map(Sealer::new);
    if let Some(sealer) = &sealer {
        file.write_all(sealer.header())
            .await
            .map_err(StreamError::Io)?;
    }
    let mut hasher = Sha256::new();
    let mut size: u64 = 0;
    let mut prefix: Vec<u8> = Vec::with_capacity(SNIFF_PREFIX_BYTES);
    while let Some(chunk) = body.next().await {
        let bytes = &*chunk.map_err(|()| StreamError::Body)?;
        size = size.saturating_add(bytes.len() as u64);
        if size > max_bytes {
            return Err(StreamError::TooLarge);
        }
        hasher.update(bytes);
        if prefix.len() < SNIFF_PREFIX_BYTES {
            let room = SNIFF_PREFIX_BYTES - prefix.len();
            prefix.extend_from_slice(&bytes[..bytes.len().min(room)]);
        }
        let written = match &mut sealer {
            Some(sealer) => file.write_all(&sealer.push(bytes)).await,
            None => file.write_all(bytes).await,
        };
        written.map_err(StreamError::Io)?;
    }
    if let Some(sealer) = sealer {
        file.write_all(&sealer.finish())
            .await
            .map_err(StreamError::Io)?;
    }
    file.flush().await.map_err(StreamError::Io)?;
    Ok((to_hex(&hasher.finalize()), size, prefix))
}

#[cfg(test)]
mod tests;

#[cfg(test)]
#[path = "stream/sealed_tests.rs"]
mod sealed_tests;
