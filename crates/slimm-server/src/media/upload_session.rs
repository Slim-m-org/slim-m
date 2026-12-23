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
use tokio::io::{AsyncSeekExt, AsyncWriteExt};
use uuid::Uuid;

use super::blob_ledger::BlobLedger;
use super::blob_store::{Sealing, UploadedFile};
use super::content_place::{ContentKind, ContentTarget, Prepared, place_prepared, prepare_temp};
use super::durable::{Name, Settling};
use super::sealed_blob::BlobKeys;
use crate::store::VoiceInfo;

mod complete;
mod disk;
mod migrate;
mod open;
mod sealed;
mod sweep;

pub use complete::Completing;
pub use open::Opened;

use disk::{
    RunningHash, activity_file, blocking, discard_dir, last_activity_ms, list_sessions,
    read_status, remove_dir,
};

/// Largest single part. Comfortably under Cloudflare's 100 MB request cap.
pub const UPLOAD_PART_MAX_BYTES: u64 = 64 * 1024 * 1024;

/// How long an unfinished session keeps its bytes before the sweep drops it.
pub const UPLOAD_SESSION_TTL: Duration = Duration::from_secs(24 * 60 * 60);

/// How long a session may go without a byte before it stops holding room against the ceiling.
pub const UPLOAD_SESSION_IDLE: Duration = Duration::from_secs(10 * 60);

/// How long a session that holds bytes may go without one before its client counts as gone: it
/// stops holding the open-session cap and the sweep drops it. A client gives up retrying after
/// ten minutes, so past this only a manual retry would come back, and that one sends the file again.
pub const UPLOAD_SESSION_ABANDONED: Duration = Duration::from_secs(60 * 60);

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
    /// Set when the finished file is a voice message, as `POST /attachments?voice=true` marks one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub voice: Option<VoiceInfo>,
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

/// A finished session whose bytes are checked and hashed, waiting to be placed.
pub struct PreparedSession {
    copy: Prepared,
    dir: PathBuf,
}

/// What open sessions claim: their declared sizes, and the part of those not yet received.
///
/// The free-space floor is read off the volume, which the received parts already lowered, so it
/// is charged only `unwritten`; the total-bytes ceiling counts the whole `declared`.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Reserved {
    pub declared: u64,
    pub unwritten: u64,
}

impl Reserved {
    pub fn with(self, declared: u64, unwritten: u64) -> Self {
        Self {
            declared: self.declared.saturating_add(declared),
            unwritten: self.unwritten.saturating_add(unwritten),
        }
    }
}

/// Handle to the sessions directory; cheap to clone.
#[derive(Debug, Clone)]
pub struct Uploads {
    dir: PathBuf,
    attachments_dir: PathBuf,
    in_flight: Arc<Mutex<HashSet<Uuid>>>,
    running: Arc<Mutex<HashMap<Uuid, RunningHash>>>,
    completed: Arc<Mutex<HashMap<Uuid, CompletedUpload>>>,
    /// Write-held by [`Uploads::hold_completions`] in tests; a completion reads it before claiming.
    claim_gate: Arc<tokio::sync::RwLock<()>>,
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
            claim_gate: Arc::default(),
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

    /// The session's metadata and how many bytes it holds, or `None` if it
    /// does not exist.
    pub async fn status(&self, id: Uuid) -> io::Result<Option<(UploadMeta, u64)>> {
        let dir = self.session_dir(id);
        blocking(move || read_status(&dir)).await
    }

    /// Every unexpired session except `exclude`, leaving out a session that has gone
    /// [`UPLOAD_SESSION_IDLE`] without receiving a byte.
    pub async fn reserved_bytes(&self, exclude: Option<Uuid>, now_ms: i64) -> io::Result<Reserved> {
        let dir = self.dir.clone();
        let cutoff = now_ms - UPLOAD_SESSION_TTL.as_millis() as i64;
        let idle_cutoff = now_ms - UPLOAD_SESSION_IDLE.as_millis() as i64;
        let in_flight = self.in_flight.clone();
        blocking(move || {
            Ok(list_sessions(&dir)?
                .filter(|(path, meta)| {
                    let own = session_id(path);
                    let writing = own.is_some_and(|id| {
                        in_flight
                            .lock()
                            .unwrap_or_else(std::sync::PoisonError::into_inner)
                            .contains(&id)
                    });
                    let active = writing || last_activity_ms(path, meta) >= idle_cutoff;
                    meta.created_at >= cutoff && active && (own.is_none() || own != exclude)
                })
                .fold(Reserved::default(), |sum, (path, meta)| {
                    let received = read_status(&path)
                        .ok()
                        .flatten()
                        .map_or(0, |(_, held)| held);
                    sum.with(meta.size, meta.size.saturating_sub(received))
                }))
        })
        .await
    }

    /// Appends `body` at `offset`, returning the new length. Refuses a part
    /// that does not start exactly where the data ends, so a retried part can
    /// never be written twice.
    ///
    /// A session discarded while the part arrives reads as [`AppendError::Missing`], whatever the
    /// writes into its removed directory did.
    pub async fn append<S, B, E>(&self, id: Uuid, offset: u64, body: S) -> Result<u64, AppendError>
    where
        S: Stream<Item = Result<B, E>>,
        B: AsRef<[u8]>,
    {
        let _claim = self.claim(id).ok_or(AppendError::Busy)?;
        let dir = self.session_dir(id);
        let appended = self.append_claimed(id, &dir, offset, body).await;
        let found = !matches!(appended, Err(AppendError::Missing));
        if found && self.vanished(id, &dir) {
            tracing::info!(upload = %id, "an upload session was discarded while a part arrived");
            return Err(AppendError::Missing);
        }
        appended
    }

    /// Whether session `id` was discarded, dropping the hash a part in flight carried for it.
    fn vanished(&self, id: Uuid, dir: &std::path::Path) -> bool {
        let gone = !dir.join(META_FILE).exists();
        if gone {
            self.lock_running().remove(&id);
        }
        gone
    }

    async fn append_claimed<S, B, E>(
        &self,
        id: Uuid,
        dir: &std::path::Path,
        offset: u64,
        body: S,
    ) -> Result<u64, AppendError>
    where
        S: Stream<Item = Result<B, E>>,
        B: AsRef<[u8]>,
    {
        let dir = dir.to_path_buf();
        let status_dir = dir.clone();
        let (meta, held) = blocking(move || read_status(&status_dir))
            .await
            .map_err(AppendError::Io)?
            .ok_or(AppendError::Missing)?;
        let expired_before = crate::store::now_ms() - UPLOAD_SESSION_TTL.as_millis() as i64;
        if meta.created_at < expired_before {
            return Err(AppendError::Missing);
        }
        if held != offset {
            return Err(AppendError::OffsetMismatch(held));
        }
        self.seal_if_plain(&dir).await.map_err(AppendError::Io)?;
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
        // Positioned, not appending, so a write a dropped part left pending lands where its bytes belong.
        let mut file = tokio::fs::OpenOptions::new()
            .write(true)
            .open(dir.join(DATA_FILE))
            .await
            .map_err(AppendError::Io)?;
        file.seek(std::io::SeekFrom::Start(offset))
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
        let prepared = self.prepare(id, hex_id).await?;
        self.place_prepared(prepared).await
    }

    /// Seals and hashes a finished session ahead of [`place_prepared`](Self::place_prepared), so a
    /// caller holding the blob guard for the placing does not also hold it for reading the file.
    pub async fn prepare(&self, id: Uuid, hex_id: &str) -> io::Result<PreparedSession> {
        self.prepare_named(id, hex_id, ContentKind::Attachment, Name::Content)
            .await
    }

    /// Places a session [`prepare`](Self::prepare) made ready, then removes the session.
    pub async fn place_prepared(&self, prepared: PreparedSession) -> io::Result<()> {
        let PreparedSession { copy, dir } = prepared;
        place_prepared(copy, Settling::Alone, &self.ledger).await?;
        blocking(move || remove_dir(&dir)).await
    }

    /// [`prepare`](Self::prepare) as the kept original of attachment `sha256_hex`, a name several
    /// uploads can map to, where a file already there stays.
    pub async fn prepare_as_original_of(
        &self,
        id: Uuid,
        sha256_hex: &str,
    ) -> io::Result<PreparedSession> {
        self.prepare_named(id, sha256_hex, ContentKind::Original, Name::Shared)
            .await
    }

    async fn prepare_named(
        &self,
        id: Uuid,
        sha256_hex: &str,
        content: ContentKind,
        kind: Name,
    ) -> io::Result<PreparedSession> {
        self.lock_running().remove(&id);
        let dir = self.session_dir(id);
        let status_dir = dir.clone();
        let (meta, held) = blocking(move || read_status(&status_dir))
            .await?
            .ok_or_else(|| io::Error::from(io::ErrorKind::NotFound))?;
        if held != meta.size {
            return Err(io::Error::other("the upload session is not complete"));
        }
        self.seal_if_plain(&dir).await?;
        let (source, keys) = if sealed::is_sealed(&dir) {
            let keys = self.keys()?;
            let finalized = dir.clone();
            let finalizing = keys.clone();
            let data = blocking(move || sealed::finalize(&finalized, &finalizing)).await?;
            (data, Some(keys))
        } else {
            (dir.join(DATA_FILE), None)
        };
        let target = ContentTarget {
            dir: self.attachments_dir.clone(),
            sha256_hex,
            kind: content,
        };
        let copy = prepare_temp(source, &target, keys.as_deref(), (kind, meta.size)).await?;
        Ok(PreparedSession { copy, dir })
    }

    /// Moves session `dir` into the sealed format when it is plain and sealing is on, so no byte
    /// reaches a content name or grows on disk in plaintext once keys exist.
    async fn seal_if_plain(&self, dir: &std::path::Path) -> io::Result<()> {
        let Some(keys) = self.sealing.upload_keys() else {
            return Ok(());
        };
        let dir = dir.to_path_buf();
        blocking(move || {
            if sealed::is_sealed(&dir) && !dir.join(DATA_FILE).exists() {
                return Ok(());
            }
            migrate::seal_plain_session(&dir, keys)
        })
        .await
    }

    /// Removes session `id`, also while a part or a completion holds it: that request then finds
    /// the session missing.
    pub async fn discard(&self, id: Uuid) -> io::Result<()> {
        self.lock_running().remove(&id);
        let dir = self.session_dir(id);
        blocking(move || discard_dir(&dir)).await
    }
}

/// The session id a directory under the sessions root is named for.
fn session_id(path: &std::path::Path) -> Option<Uuid> {
    path.file_name()
        .and_then(std::ffi::OsStr::to_str)
        .and_then(|n| Uuid::parse_str(n).ok())
}

#[cfg(test)]
mod prepared_tests;
#[cfg(test)]
mod tests;
