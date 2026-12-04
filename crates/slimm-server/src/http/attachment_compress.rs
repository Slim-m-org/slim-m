// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The space's photo compression, applied to an upload between the checks that
//! admit it and the moment it is stored. Shared by the single-request upload
//! and the resumable one, which differ only in where the received bytes wait.

use sha2::{Digest, Sha256};
use uuid::Uuid;

use super::AppState;
use super::error::ApiError;
use super::panic_guard;
use super::storage_room::reserve_room;
use crate::ids::UserId;
use crate::media::compress::{self, Compressed, Policy};
use crate::media::{self, PendingAttachment, UploadedFile, Uploads};
use crate::store::{AttachmentSummary, KeptOriginal, OriginalInfo};

/// Where the bytes as uploaded wait, until they are kept as the original or dropped.
pub(super) enum Received {
    Pending(PendingAttachment),
    Session(Uploads, Uuid),
}

impl Received {
    async fn keep_as_original_of(self, media: &media::Media, hex_id: &str) -> std::io::Result<()> {
        match self {
            Self::Pending(pending) => pending.commit_as_original_of(hex_id).await,
            Self::Session(uploads, id) => uploads.place_at(id, media.original_path(hex_id)).await,
        }
    }

    /// The session whose declared size is already counted, so storing its bytes is not charged twice.
    fn session_id(&self) -> Option<Uuid> {
        match self {
            Self::Pending(_) => None,
            Self::Session(_, id) => Some(*id),
        }
    }

    async fn discard(self) -> std::io::Result<()> {
        match self {
            Self::Pending(pending) => pending.abandon().await,
            Self::Session(uploads, id) => uploads.discard(id).await,
        }
    }
}

/// A compressed stand-in for an upload, ready to be stored.
pub(super) struct Replacement {
    compressed: Compressed,
    hex_id: String,
    filename: String,
    original: Option<KeptOriginal>,
    /// The kept original with its metadata removed, when removing it changed the bytes.
    original_bytes: Option<Vec<u8>>,
}

/// A stored file's replacement bytes, and the stripped original to keep beside them.
struct Prepared {
    compressed: Compressed,
    original_bytes: Option<Vec<u8>>,
}

/// The file to store in place of the upload at `path`, or `None` to store it
/// as sent: it is not a photo, it needs no change, or nothing could be done
/// with it. Compression is tried when the space has it on; the metadata policy
/// applies whether or not it ran or produced anything. `prefix` is the file's
/// leading bytes, from the upload's own sniff.
pub(super) async fn prepare(
    state: &AppState,
    received: &UploadedFile,
    size: u64,
    prefix: &[u8],
    filename: &str,
) -> Result<Option<Replacement>, ApiError> {
    let settings = state.store.media_compression().await?;
    let policy = Policy {
        extensions: settings.extensions,
        metadata: settings.metadata,
    };
    let compressed = if settings.enabled && size <= compress::MAX_SOURCE_BYTES {
        compress_upload(
            state,
            received,
            size,
            prefix,
            &policy,
            settings.keep_original,
        )
        .await
    } else {
        None
    };
    let kept = compressed.is_some() && settings.keep_original;
    let prepared = match compressed {
        Some(prepared) => prepared,
        None => match strip_only(state, received, size, prefix, policy.metadata).await {
            Some(compressed) => Prepared {
                compressed,
                original_bytes: None,
            },
            None => return Ok(None),
        },
    };
    let Prepared {
        compressed,
        original_bytes,
    } = prepared;
    let hex_id = media::to_hex(&Sha256::digest(&compressed.bytes));
    let original = kept.then(|| KeptOriginal {
        size: i64::try_from(original_bytes.as_ref().map_or(size, |b| b.len() as u64))
            .unwrap_or(i64::MAX),
        content_type: media::attachment_content_type(prefix).to_owned(),
        filename: filename.to_owned(),
    });
    Ok(Some(Replacement {
        filename: renamed(filename, &compressed, prefix),
        compressed,
        hex_id,
        original,
        original_bytes,
    }))
}

async fn compress_upload(
    state: &AppState,
    received: &UploadedFile,
    size: u64,
    prefix: &[u8],
    policy: &Policy,
    keep_original: bool,
) -> Option<Prepared> {
    let kind = compress::eligible_kind(prefix, policy)?;
    let (slot, bytes) = match header_candidate(received, kind).await {
        Some(candidate) => {
            let estimate = compress::peak_bytes(candidate, size, &compress::DEFAULT_SETTINGS);
            let Some(slot) = state.media.admit_memory(estimate).await else {
                refused(estimate);
                return None;
            };
            (slot, read_upload(received).await)
        }
        None => {
            // The size is not known until the file is read, so the source bytes are reserved first.
            let slot = state.media.admit_memory(size).await?;
            (slot, read_upload(received).await)
        }
    };
    let bytes = bytes?;
    let candidate = compress::inspect(kind, &bytes)?;
    let mut slot = slot;
    let estimate = compress::peak_bytes(candidate, size, &compress::DEFAULT_SETTINGS);
    let held = slot.num_permits() as u64 * MIB;
    if held < estimate {
        match state.media.admit_memory(estimate - held).await {
            Some(rest) => slot.merge(rest),
            None => {
                refused(estimate);
                return None;
            }
        }
    }
    let _slot = slot;
    let policy = policy.clone();
    panic_guard::spawn_blocking_contained(move || {
        let compressed =
            compress::compress(candidate, &bytes, &policy, &compress::DEFAULT_SETTINGS)?;
        let original_bytes = keep_original
            .then(|| compress::strip_metadata(kind, &bytes, policy.metadata))
            .flatten();
        Some(Prepared {
            compressed,
            original_bytes,
        })
    })
    .await
    .unwrap_or_else(|err| {
        tracing::error!(error = ?err, "photo compression panicked; storing the upload as sent");
        None
    })
}

/// The upload with only its metadata removed, for a photo that was not compressed.
async fn strip_only(
    state: &AppState,
    received: &UploadedFile,
    size: u64,
    prefix: &[u8],
    metadata: compress::Metadata,
) -> Option<Compressed> {
    let kind = compress::Kind::sniff(prefix)?;
    if metadata == compress::Metadata::Keep || size > compress::MAX_SOURCE_BYTES {
        return None;
    }
    let Some(_slot) = state.media.admit_memory(size.saturating_mul(2)).await else {
        tracing::warn!(
            size,
            "no room to remove an upload's metadata; storing it as sent"
        );
        return None;
    };
    let bytes = read_upload(received).await?;
    panic_guard::spawn_blocking_contained(move || compress::strip_only(kind, &bytes, metadata))
        .await
        .unwrap_or_else(|err| {
            tracing::error!(error = ?err, "removing an upload's metadata panicked; storing it as sent");
            None
        })
}

const MIB: u64 = 1024 * 1024;

/// How much of the file is read to learn its dimensions before it is read whole.
const HEADER_BYTES: usize = 1024 * 1024;

fn refused(estimate: u64) {
    tracing::warn!(
        estimate,
        "no room to compress an upload; storing it as sent"
    );
}

async fn read_upload(received: &UploadedFile) -> Option<Vec<u8>> {
    match received.read().await {
        Ok(bytes) => Some(bytes),
        Err(err) => {
            tracing::warn!(error = %err, "could not read an upload to compress it");
            None
        }
    }
}

/// The file's format and size from its first bytes alone, so its memory can be reserved before it is read.
async fn header_candidate(
    received: &UploadedFile,
    kind: compress::Kind,
) -> Option<compress::Candidate> {
    let head = received.read_head(HEADER_BYTES as u64).await.ok()?;
    compress::inspect(kind, &head)
}

/// The upload's name, with the extension of the format it was converted to when that changed.
fn renamed(filename: &str, compressed: &Compressed, prefix: &[u8]) -> String {
    if media::sniff_content_type(prefix) == Some(compressed.content_type) {
        return filename.to_owned();
    }
    let stem = filename.rsplit_once('.').map_or(filename, |(stem, _)| stem);
    let stem = if stem.is_empty() { "file" } else { stem };
    format!("{stem}.{}", compressed.extension)
}

impl Replacement {
    /// Stores the compressed file and its row, keeping or dropping the original,
    /// and describes the attachment a client now references.
    pub(super) async fn store(
        self,
        state: &AppState,
        uploader: UserId,
        received: Received,
    ) -> Result<AttachmentSummary, ApiError> {
        let Self {
            compressed,
            hex_id,
            filename,
            original,
            original_bytes,
        } = self;
        let size = i64::try_from(compressed.bytes.len()).unwrap_or(i64::MAX);
        let kept = original.as_ref().map_or(0, |o| o.size);
        let exclude = received.session_id();
        let _reservation = match reserve_room(state, size.saturating_add(kept), exclude).await {
            Ok(reservation) => reservation,
            Err(err) => {
                // A refused session stays, so the client can complete it again once there is room.
                if exclude.is_none() {
                    received.discard().await.ok();
                }
                return Err(err);
            }
        };
        let sha256 = media::from_hex(&hex_id).expect("a hex id from sha256 is well-formed hex");
        let placing = state.media.blob_guard().await;
        let stored = async {
            state
                .media
                .write_attachment(&hex_id, compressed.bytes)
                .await?;
            match (&original, original_bytes) {
                (Some(_), Some(bytes)) => {
                    state.media.write_original(&hex_id, bytes).await?;
                    received.discard().await
                }
                (Some(_), None) => received.keep_as_original_of(&state.media, &hex_id).await,
                (None, _) => received.discard().await,
            }
        }
        .await;
        stored.map_err(|err| {
            tracing::error!(error = %err, "failed to store a compressed attachment");
            ApiError::Internal
        })?;
        match &original {
            Some(original) => {
                state
                    .store
                    .store_attachment_with_original(
                        &sha256,
                        size,
                        compressed.content_type,
                        &filename,
                        Some(uploader),
                        original,
                    )
                    .await?;
            }
            None => {
                state
                    .store
                    .store_attachment(
                        &sha256,
                        size,
                        compressed.content_type,
                        &filename,
                        Some(uploader),
                    )
                    .await?;
            }
        }
        drop(placing);
        state
            .media
            .prewarm_preview(&hex_id, compressed.content_type);
        Ok(AttachmentSummary {
            id: hex_id,
            filename,
            content_type: compressed.content_type.to_owned(),
            size,
            spoiler: false,
            voice: None,
            transcript: None,
            original: original.map(|o| OriginalInfo {
                size: o.size,
                filename: o.filename,
            }),
        })
    }
}
