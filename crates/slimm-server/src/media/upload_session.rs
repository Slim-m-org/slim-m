// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Resumable uploads: one large attachment sent as ordered parts, each its
//! own request, so no single request crosses a proxy's body cap (Cloudflare's
//! is 100 MB) or read timeout.
//!
//! A session is a directory holding `meta.json` and the `data` received so
//! far. The data file's length is the resume offset, so a session survives a
//! dropped connection and a server restart alike, and a part cut short
//! mid-stream still leaves only bytes that belong where they landed. Parts
//! are hashed as they arrive, so completing a large file is instant; only a
//! session that outlived a restart is re-read from disk.

use std::collections::{HashMap, HashSet};
use std::io;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use futures_util::{Stream, StreamExt};
use serde::{Deserialize, Serialize};
use tokio::io::AsyncWriteExt;
use uuid::Uuid;

use super::blob_ledger::BlobLedger;
use super::blob_store::{Sealing, UploadedFile};
use super::content_place::{ContentKind, ContentTarget, place_temp};
use super::durable::Name;
use super::sealed_blob::BlobKeys;

mod disk;
mod sealed;

use disk::{
    RunningHash, activity_file, blocking, hash_file, last_activity_ms, list_sessions, read_meta,
    read_status, remove_dir,
};

/// Largest single part. Comfortably under Cloudflare's 100 MB request cap.
pub const UPLOAD_PART_MAX_BYTES: u64 = 64 * 1024 * 1024;

/// How long an unfinished session keeps its bytes before the sweep drops it.
pub const UPLOAD_SESSION_TTL: Duration = Duration::from_secs(24 * 60 * 60);

/// How long a session may go without a byte before it stops holding room against the ceiling.
pub const UPLOAD_SESSION_IDLE: Duration = Duration::from_secs(10 * 60);

/// How long a finished session's id still answers a repeated completion.
const COMPLETED_RETENTION: Duration = Duration::from_secs(10 * 60);

/// Open sessions one member may hold at once, since each reserves disk.
pub const MAX_OPEN_SESSIONS_PER_USER: usize = 8;

/// Leading bytes handed back for sniffing; matches `stream::SNIFF_PREFIX_BYTES`.
const SNIFF_PREFIX_BYTES: usize = 512;

const META_FILE: &str = "meta.json";
const DATA_FILE: &str = "data";

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct UploadMeta {
    /// The uploader's id, as text.
    pub user_id: String,
    pub filename: String,
    pub size: u64,
    pub created_at: i64,
}

/// Why a part was not appended.
#[derive(Debug)]
pub enum AppendError {
    /// No such session.
    Missing,
    /// Another request is writing this session right now.
    Busy,
    /// The part did not start where the data ends; carries the real offset.
    OffsetMismatch(u64),
    /// The part is over [`UPLOAD_PART_MAX_BYTES`] or runs past the declared size.
    TooLarge,
    /// The client's stream failed; the bytes that did arrive are kept.
    Body,
    Io(io::Error),
}

/// A session whose bytes are all in, hashed and ready to place.
#[derive(Debug)]
pub struct FinishedUpload {
    pub hex_id: String,
    pub size: u64,
    pub sniff_prefix: Vec<u8>,
}

/// Handle to the sessions directory; cheap to clone.
#[derive(Debug, Clone)]
pub struct Uploads {
    dir: PathBuf,
    attachments_dir: PathBuf,
    in_flight: Arc<Mutex<HashSet<Uuid>>>,
    running: Arc<Mutex<HashMap<Uuid, RunningHash>>>,
    completed: Arc<Mutex<HashMap<Uuid, CompletedUpload>>>,
    sealing: Sealing,
    ledger: BlobLedger,
}

/// Which attachment a finished session became, kept briefly so a lost response can be replayed.
#[derive(Debug, Clone)]
struct CompletedUpload {
    user_id: String,
    attachment_id: String,
    at: std::time::Instant,
}

/// Marks a session busy until dropped, so two requests never write one file.
struct Claim {
    in_flight: Arc<Mutex<HashSet<Uuid>>>,
    id: Uuid,
}

impl Drop for Claim {
    fn drop(&mut self) {
        self.in_flight
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .remove(&self.id);
    }
}

impl Uploads {
    pub(super) fn new(dir: PathBuf, attachments_dir: PathBuf) -> Self {
        Self {
            dir,
            attachments_dir,
            in_flight: Arc::default(),
            running: Arc::default(),
            completed: Arc::default(),
            sealing: Sealing::default(),
            ledger: BlobLedger::default(),
        }
    }

    pub(super) fn use_ledger(&mut self, ledger: BlobLedger) {
        self.ledger = ledger;
    }

    pub(super) fn use_sealing(&mut self, sealing: Sealing) {
        self.sealing = sealing;
    }

    /// The keys a sealed session reads and writes under, even once sealing new ones is off.
    fn keys(&self) -> io::Result<Arc<BlobKeys>> {
        self.sealing
            .keys_arc()
            .ok_or_else(|| io::Error::other("a sealed upload session needs the blob keys"))
    }

    fn lock_completed(&self) -> std::sync::MutexGuard<'_, HashMap<Uuid, CompletedUpload>> {
        self.completed
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// Remembers the attachment a finished session became, for [`completed_attachment`](Self::completed_attachment).
    pub fn remember_completed(&self, id: Uuid, user_id: String, attachment_id: String) {
        let mut completed = self.lock_completed();
        completed.retain(|_, done| done.at.elapsed() < COMPLETED_RETENTION);
        let at = std::time::Instant::now();
        completed.insert(
            id,
            CompletedUpload {
                user_id,
                attachment_id,
                at,
            },
        );
    }

    /// The attachment `user_id`'s finished session `id` became, while it is still remembered.
    pub fn completed_attachment(&self, id: Uuid, user_id: &str) -> Option<String> {
        let completed = self.lock_completed();
        let done = completed.get(&id)?;
        (done.user_id == user_id && done.at.elapsed() < COMPLETED_RETENTION)
            .then(|| done.attachment_id.clone())
    }

    fn lock_running(&self) -> std::sync::MutexGuard<'_, HashMap<Uuid, RunningHash>> {
        self.running
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// The carried hash if it covers exactly `offset` bytes; `None` means the
    /// session will be re-read from disk when it completes.
    fn take_running(&self, id: Uuid, offset: u64) -> Option<RunningHash> {
        let carried = self.lock_running().remove(&id);
        match carried {
            Some(running) if running.offset == offset => Some(running),
            _ if offset == 0 => Some(RunningHash::empty()),
            _ => None,
        }
    }

    fn session_dir(&self, id: Uuid) -> PathBuf {
        self.dir.join(id.to_string())
    }

    fn claim(&self, id: Uuid) -> Option<Claim> {
        let mut set = self
            .in_flight
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        set.insert(id).then(|| Claim {
            in_flight: self.in_flight.clone(),
            id,
        })
    }

    pub async fn create(&self, meta: UploadMeta) -> io::Result<Uuid> {
        let id = Uuid::now_v7();
        let dir = self.session_dir(id);
        let json = serde_json::to_vec(&meta).map_err(io::Error::other)?;
        let seal = self.sealing.upload_keys().is_some();
        blocking(move || {
            std::fs::create_dir_all(&dir)?;
            if seal {
                sealed::create(&dir)?;
            } else {
                std::fs::File::create(dir.join(DATA_FILE))?;
            }
            std::fs::write(dir.join(META_FILE), json)
        })
        .await?;
        Ok(id)
    }

    /// The session's metadata and how many bytes it holds, or `None` if it
    /// does not exist.
    pub async fn status(&self, id: Uuid) -> io::Result<Option<(UploadMeta, u64)>> {
        let dir = self.session_dir(id);
        blocking(move || read_status(&dir)).await
    }

    /// How many sessions `user_id` holds open.
    pub async fn open_sessions_for(&self, user_id: String) -> io::Result<usize> {
        let dir = self.dir.clone();
        blocking(move || {
            Ok(list_sessions(&dir)?
                .filter(|(_, meta)| meta.user_id == user_id)
                .count())
        })
        .await
    }

    /// Declared bytes of every unexpired session except `exclude`, leaving out
    /// a session that has gone [`UPLOAD_SESSION_IDLE`] without receiving a byte.
    pub async fn reserved_bytes(&self, exclude: Option<Uuid>, now_ms: i64) -> io::Result<u64> {
        let dir = self.dir.clone();
        let cutoff = now_ms - UPLOAD_SESSION_TTL.as_millis() as i64;
        let idle_cutoff = now_ms - UPLOAD_SESSION_IDLE.as_millis() as i64;
        let in_flight = self.in_flight.clone();
        blocking(move || {
            Ok(list_sessions(&dir)?
                .filter(|(path, meta)| {
                    let own = path
                        .file_name()
                        .and_then(|n| n.to_str())
                        .and_then(|n| Uuid::parse_str(n).ok());
                    let writing = own.is_some_and(|id| {
                        in_flight
                            .lock()
                            .unwrap_or_else(std::sync::PoisonError::into_inner)
                            .contains(&id)
                    });
                    let active = writing || last_activity_ms(path, meta) >= idle_cutoff;
                    meta.created_at >= cutoff && active && (own.is_none() || own != exclude)
                })
                .fold(0u64, |sum, (_, meta)| sum.saturating_add(meta.size)))
        })
        .await
    }

    /// Appends `body` at `offset`, returning the new length. Refuses a part
    /// that does not start exactly where the data ends, so a retried part can
    /// never be written twice.
    pub async fn append<S, B, E>(&self, id: Uuid, offset: u64, body: S) -> Result<u64, AppendError>
    where
        S: Stream<Item = Result<B, E>>,
        B: AsRef<[u8]>,
    {
        let _claim = self.claim(id).ok_or(AppendError::Busy)?;
        let dir = self.session_dir(id);
        let status_dir = dir.clone();
        let (meta, held) = blocking(move || read_status(&status_dir))
            .await
            .map_err(AppendError::Io)?
            .ok_or(AppendError::Missing)?;
        if held != offset {
            return Err(AppendError::OffsetMismatch(held));
        }
        let room = meta.size.saturating_sub(offset).min(UPLOAD_PART_MAX_BYTES);
        let mut running = self.take_running(id, offset);
        if sealed::is_sealed(&dir) {
            let keys = self.keys().map_err(AppendError::Io)?;
            let (written, outcome) =
                sealed::append_stream(&dir, keys, body, room, &mut running).await?;
            if let Some(running) = running {
                self.lock_running().insert(id, running);
            }
            return outcome.map(|()| offset + written);
        }
        let mut file = tokio::fs::OpenOptions::new()
            .append(true)
            .open(dir.join(DATA_FILE))
            .await
            .map_err(AppendError::Io)?;
        let mut body = std::pin::pin!(body);
        let mut written: u64 = 0;
        let mut outcome = Ok(());
        while let Some(chunk) = body.next().await {
            let Ok(chunk) = chunk else {
                outcome = Err(AppendError::Body);
                break;
            };
            let bytes = chunk.as_ref();
            if written + bytes.len() as u64 > room {
                outcome = Err(AppendError::TooLarge);
                break;
            }
            if let Err(err) = file.write_all(bytes).await {
                outcome = Err(AppendError::Io(err));
                break;
            }
            written += bytes.len() as u64;
            if let Some(running) = running.as_mut() {
                running.update(bytes);
            }
        }
        file.flush().await.map_err(AppendError::Io)?;
        if let Some(running) = running {
            self.lock_running().insert(id, running);
        }
        outcome.map(|()| offset + written)
    }

    /// Hashes a complete session and returns what the caller needs to
    /// decide whether to [`place`](Self::place) it. `None` when the session
    /// is missing or still short of its declared size.
    pub async fn finish(&self, id: Uuid) -> Result<Option<FinishedUpload>, AppendError> {
        let _claim = self.claim(id).ok_or(AppendError::Busy)?;
        let dir = self.session_dir(id);
        let status_dir = dir.clone();
        let Some((meta, held)) = blocking(move || read_status(&status_dir))
            .await
            .map_err(AppendError::Io)?
        else {
            return Ok(None);
        };
        if held != meta.size {
            return Ok(None);
        }
        let sealed_session = sealed::is_sealed(&dir);
        let received = if sealed_session {
            let keys = self.keys().map_err(AppendError::Io)?;
            let finalized = dir.clone();
            let data = blocking(move || sealed::finalize(&finalized, &keys))
                .await
                .map_err(AppendError::Io)?;
            UploadedFile::new(data, self.sealing.keys_arc())
        } else {
            UploadedFile::new(dir.join(DATA_FILE), None)
        };
        let running = self.take_running(id, held).filter(|r| r.offset == held);
        if let (Some(running), false) = (running.as_ref(), sealed_session) {
            return Ok(Some(running.clone().finish()));
        }
        // A sealed session is re-read whole, so a damaged chunk fails here and not after publishing.
        let stored = blocking(move || hash_file(received.open_sync()?))
            .await
            .map_err(AppendError::Io)?;
        let mismatch = running.is_some_and(|r| r.finish().hex_id != stored.hex_id);
        if mismatch {
            return Err(AppendError::Io(io::Error::from(io::ErrorKind::InvalidData)));
        }
        Ok(Some(stored))
    }

    /// The file whose write time is session `id`'s last activity.
    pub fn activity_file(&self, id: Uuid) -> PathBuf {
        activity_file(&self.session_dir(id))
    }

    /// A finished session's bytes, for compression to read before they are placed.
    pub fn received(&self, id: Uuid) -> UploadedFile {
        let dir = self.session_dir(id);
        if sealed::is_sealed(&dir) {
            UploadedFile::new(dir.join(sealed::DATA_FILE), self.sealing.keys_arc())
        } else {
            UploadedFile::new(dir.join(DATA_FILE), None)
        }
    }

    /// Moves a finished session's bytes to their content name, or drops
    /// them when those bytes are already stored, then removes the session.
    pub async fn place(&self, id: Uuid, hex_id: &str) -> io::Result<()> {
        self.place_named(id, hex_id, ContentKind::Attachment, Name::Content)
            .await
    }

    /// [`place`](Self::place) as the kept original of attachment `sha256_hex`, a name several
    /// uploads can map to, where a file already there stays.
    pub async fn place_as_original_of(&self, id: Uuid, sha256_hex: &str) -> io::Result<()> {
        self.place_named(id, sha256_hex, ContentKind::Original, Name::Shared)
            .await
    }

    async fn place_named(
        &self,
        id: Uuid,
        sha256_hex: &str,
        content: ContentKind,
        kind: Name,
    ) -> io::Result<()> {
        self.lock_running().remove(&id);
        let dir = self.session_dir(id);
        let status_dir = dir.clone();
        let (meta, held) = blocking(move || read_status(&status_dir))
            .await?
            .ok_or_else(|| io::Error::from(io::ErrorKind::NotFound))?;
        if held != meta.size {
            return Err(io::Error::other("the upload session is not complete"));
        }
        let (source, keys) = if sealed::is_sealed(&dir) {
            (dir.join(sealed::DATA_FILE), Some(self.keys()?))
        } else {
            (dir.join(DATA_FILE), None)
        };
        let target = ContentTarget {
            dir: self.attachments_dir.clone(),
            sha256_hex,
            kind: content,
        };
        place_temp(
            source,
            target,
            keys.as_deref(),
            (kind, meta.size),
            &self.ledger,
        )
        .await?;
        blocking(move || remove_dir(&dir)).await
    }

    pub async fn discard(&self, id: Uuid) -> io::Result<()> {
        self.lock_running().remove(&id);
        let dir = self.session_dir(id);
        blocking(move || remove_dir(&dir)).await
    }

    /// Removes sessions older than [`UPLOAD_SESSION_TTL`] and any directory
    /// without readable metadata; returns how many went.
    pub async fn sweep_expired(&self, now_ms: i64) -> io::Result<usize> {
        let dir = self.dir.clone();
        let in_flight = self.in_flight.clone();
        let running = self.running.clone();
        let cutoff = now_ms - UPLOAD_SESSION_TTL.as_millis() as i64;
        blocking(move || {
            let mut removed = 0;
            for entry in std::fs::read_dir(&dir)? {
                let path = entry?.path();
                let id = path
                    .file_name()
                    .and_then(std::ffi::OsStr::to_str)
                    .and_then(|n| Uuid::parse_str(n).ok());
                let busy = id.is_some_and(|id| {
                    in_flight
                        .lock()
                        .unwrap_or_else(std::sync::PoisonError::into_inner)
                        .contains(&id)
                });
                let expired = read_meta(&path).is_none_or(|meta| meta.created_at < cutoff);
                if expired && !busy {
                    remove_dir(&path)?;
                    if let Some(id) = id {
                        running
                            .lock()
                            .unwrap_or_else(std::sync::PoisonError::into_inner)
                            .remove(&id);
                    }
                    removed += 1;
                }
            }
            Ok(removed)
        })
        .await
    }
}

#[cfg(test)]
mod tests;
