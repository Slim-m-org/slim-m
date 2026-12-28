// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Filesystem-backed storage for attachment and avatar bytes. The
//! content-type allowlist that decides what may be stored and served at all
//! lives in [`content_type`], split out to keep this file under the review
//! budget once the allowlist grew past a handful of image types.
//!
//! Blobs live on disk beside the database rather than as SQLite rows:
//! Litestream replicates only the database file, so multi-megabyte blobs in
//! it would bloat exactly what gets streamed for no backup benefit. See
//! `deploy/README.md` for the backup gap this deliberately leaves.
//!
//! Every write lands via a temp-file-then-rename in the same directory, so a
//! concurrent read of a path being replaced (an avatar overwrite) never
//! observes a partially written file: rename is atomic within one filesystem.
//! The bytes are synced before the rename and the directory after it (see [`durable`]), so a
//! power loss cannot leave a content-addressed name over an empty or short file.
//! File is written before any database row is updated to point at it, so a
//! crash between the two steps leaves an orphaned file (harmless, reclaimed
//! by the sweep or simply wasted bytes) rather than a row that promises bytes
//! which do not exist.
//!
//! `SLIMM_ATTACHMENTS_DIR` and `SLIMM_ATTACHMENT_MAX_BYTES` are ordinary
//! fields on the shared `Config` struct (see `src/config.rs`); this module
//! only turns the resulting path and byte limit into a working [`Media`]
//! handle.

use std::io;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use futures_util::Stream;
use uuid::Uuid;

mod completed_uploads;
pub mod compress;
mod memory_budget;
pub use memory_budget::MemoryBudget;
mod admission;
mod blob_io;
mod blob_ledger;
pub mod blob_store;
mod blob_writer;
mod content_place;
mod content_type;
mod durable;
mod exports;
mod image_header;
mod linked_avatar;
mod listing;
mod names;
pub mod originals;
mod post_picture;
pub mod preview;
mod preview_derive;
mod preview_scale;
mod profile_image;
mod profile_record;
pub use profile_record::PictureRecord;
pub mod rekey;
pub mod sealed_blob;
mod set_aside;
pub mod together;
pub use set_aside::DAMAGED_SUFFIX;
pub mod second_files;
mod stored_blobs;
pub use stored_blobs::{Checked, Resealed};
mod stored_copy;
mod stream;
mod upload_session;
mod waiting_picture;
pub use admission::Reservation;
pub use blob_io::{AsyncBlob, BlobFile};
pub use blob_ledger::{BlobLedger, LedgerChange, Placement};
pub use blob_store::{BlobName, BlobRef, OwnedName, Sealing, UploadedFile};
pub use blob_writer::BlobWriter;
pub(crate) use completed_uploads::KeptUpload;
pub use content_type::{GENERIC_BINARY, attachment_content_type, is_inline, sniff_content_type};
pub(crate) use durable::sync_folder_of;
pub use image_header::{
    ImageHeader, ImageProblem, MAX_EMOJI_SIDE, MAX_IMAGE_PIXELS, MAX_PROFILE_IMAGE_SIDE, Motion,
    check_image, gif_file,
};
pub use names::{from_hex, rfc5987_encode, sanitize_display_filename, sanitize_filename, to_hex};
pub use profile_image::{AVATAR_SIDE, BANNER_SIDE, FitError, fit_profile_image};
pub use stream::{PendingAttachment, PreparedAttachment, StreamError};
pub use upload_session::{
    AppendError, Completing, FinishedUpload, MAX_OPEN_SESSIONS_PER_USER, Opened, PreparedSession,
    Reserved, UPLOAD_PART_MAX_BYTES, UPLOAD_SESSION_ABANDONED, UPLOAD_SESSION_IDLE,
    UPLOAD_SESSION_TTL, UploadMeta, Uploads,
};
pub use waiting_picture::{PlacedPicture, WaitingPicture};

/// Largest attachment a single upload may store, for [`Media::for_tests`],
/// which builds a handle without a `Config` to read the real default from.
/// Matches `default_attachment_max_bytes` in `src/config.rs`.
const DEFAULT_ATTACHMENT_MAX_BYTES: u64 = 1024 * 1024 * 1024;

/// How long one attachment upload may take in total.
///
/// The body idle timeout only bounds the gap between chunks, so a sender that
/// drips a byte every few seconds would otherwise hold an upload slot and its
/// temp file for as long as it likes. Long enough for a gigabyte over a slow
/// home uplink, and still finite.
const DEFAULT_UPLOAD_TIMEOUT: Duration = Duration::from_secs(30 * 60);

// --- Filesystem storage ---

/// A cloneable handle to the on-disk blob store. Cheap to clone (two
/// `PathBuf`s and a `u64`).
#[derive(Debug, Clone)]
pub struct Media {
    attachments_dir: PathBuf,
    avatars_dir: PathBuf,
    exports_dir: PathBuf,
    imports_dir: PathBuf,
    previews: preview::Previews,
    max_attachment_bytes: u64,
    /// The deployment-wide ceiling, or `None` for no ceiling. Carried here
    /// rather than on `AppState` because this is where the other size limit
    /// read out of `Config` already lives, and because `AppState` is built by
    /// hand in dozens of test files that have no opinion about it.
    max_total_attachment_bytes: Option<u64>,
    free_floor: FreeFloor,
    upload_timeout: Duration,
    uploads: Uploads,
    /// Serializes ceiling checks, so two uploads cannot both read the same stale total.
    admission: Arc<tokio::sync::Mutex<()>>,
    /// Bytes reserved by [`Media::reserve`] and not yet released.
    held: Arc<admission::Held>,
    /// Held while bytes are placed with their row, or a row's absence is
    /// checked and its bytes unlinked; see `crate::blobs`.
    blobs: Arc<tokio::sync::Mutex<()>>,
    /// Held across a profile picture's file and row changes, so a delete and an upload cannot interleave.
    profile_pictures: Arc<tokio::sync::Mutex<()>>,
    /// The picture files the last reconcile could not prove whole; see [`profile_record`].
    unproven_pictures: Arc<std::sync::Mutex<Vec<String>>>,
    memory: MemoryBudget,
    /// Keys for sealed blobs and whether new writes seal; see [`blob_store`].
    sealing: Sealing,
    /// Where sealed content blobs are recorded for the backup; see [`blob_ledger`].
    ledger: BlobLedger,
    /// Set only by [`Media::for_tests`]; always `None` in a real deployment,
    /// whose media root outlives the process on purpose.
    temp_root: Option<Arc<TempRoot>>,
}

/// How much of the volume uploads must leave free.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum FreeFloor {
    Off,
    /// The larger of [`AUTO_FREE_FLOOR_MIN_BYTES`] and 2% of the volume.
    Auto,
    Bytes(u64),
}

const AUTO_FREE_FLOOR_MIN_BYTES: u64 = 2 * 1024 * 1024 * 1024;

/// Removes the tree it names once the last [`Media`] clone holding it drops.
///
/// Behind an `Arc` because `Media` is cloned into every `AppState` and axum
/// clones that per request; deleting on the first drop would take the
/// directory out from under a live test.
#[derive(Debug)]
struct TempRoot(PathBuf);

impl Drop for TempRoot {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

impl Media {
    /// Creates the storage directories if they do not already exist. Plain
    /// synchronous I/O rather than `spawn_blocking`: this runs once at
    /// process (or test) startup, never on a request path, so a brief block
    /// costs nothing a request would ever notice.
    pub fn new(root: impl Into<PathBuf>, max_attachment_bytes: u64) -> io::Result<Self> {
        let root = root.into();
        let attachments_dir = root.join("attachments");
        let avatars_dir = root.join("avatars");
        std::fs::create_dir_all(&attachments_dir)?;
        std::fs::create_dir_all(&avatars_dir)?;
        let previews_dir = root.join("previews");
        std::fs::create_dir_all(&previews_dir)?;
        let uploads_dir = root.join("uploads");
        std::fs::create_dir_all(&uploads_dir)?;
        let exports_dir = root.join("exports");
        std::fs::create_dir_all(&exports_dir)?;
        let imports_dir = root.join("imports");
        std::fs::create_dir_all(&imports_dir)?;
        let memory = MemoryBudget::for_limit(crate::hub::memory_limit_bytes());
        Ok(Self {
            uploads: Uploads::new(uploads_dir, attachments_dir.clone()),
            admission: Arc::default(),
            held: Arc::default(),
            blobs: Arc::default(),
            profile_pictures: Arc::default(),
            unproven_pictures: Arc::default(),
            memory: memory.clone(),
            attachments_dir,
            avatars_dir,
            exports_dir,
            imports_dir,
            previews: preview::Previews::new(previews_dir, memory.clone()),
            max_attachment_bytes,
            max_total_attachment_bytes: None,
            free_floor: FreeFloor::Off,
            upload_timeout: DEFAULT_UPLOAD_TIMEOUT,
            sealing: Sealing::default(),
            ledger: BlobLedger::default(),
            temp_root: None,
        })
    }

    /// Where the export of another service lies until it is copied.
    pub fn imports_dir(&self) -> &Path {
        &self.imports_dir
    }

    /// A directory on the volume the uploads live on, for reading free disk.
    pub fn volume_dir(&self) -> &Path {
        &self.attachments_dir
    }

    /// A media store rooted in a fresh temp directory. Mirrors
    /// `PushSender::disabled()` and `VoiceService::disabled()`: a harmless
    /// stand-in so every integration test's `AppState` fixture does not have
    /// to think about storage unless it is actually exercising attachments.
    pub fn for_tests() -> Self {
        let root = std::env::temp_dir().join(format!("slimm-media-test-{}", Uuid::now_v7()));
        let mut media = Self::new(root.clone(), DEFAULT_ATTACHMENT_MAX_BYTES)
            .expect("create temp media directories");
        media.temp_root = Some(Arc::new(TempRoot(root)));
        media
    }

    /// Overrides the per-upload ceiling, consuming and returning self so a
    /// test that exercises refusal can pick a size it need not allocate.
    ///
    /// Exists so such a test can still start from [`Media::for_tests`] and
    /// keep its temp-directory guard, rather than reaching for [`Media::new`]
    /// and hand-rolling a root that nothing then deletes.
    pub fn with_attachment_max(mut self, max_attachment_bytes: u64) -> Self {
        self.max_attachment_bytes = max_attachment_bytes;
        self
    }

    pub fn max_attachment_bytes(&self) -> u64 {
        self.max_attachment_bytes
    }

    /// Sets the deployment-wide ceiling, consuming and returning self so
    /// `main` can build this in one expression.
    pub fn with_total_ceiling(mut self, ceiling: Option<u64>) -> Self {
        self.max_total_attachment_bytes = ceiling;
        self
    }

    pub fn max_total_attachment_bytes(&self) -> Option<u64> {
        self.max_total_attachment_bytes
    }

    /// Sets the free-space floor: `None` is the automatic floor, `Some(0)` turns it off.
    pub fn with_min_free_bytes(mut self, min_free: Option<u64>) -> Self {
        self.free_floor = match min_free {
            None => FreeFloor::Auto,
            Some(0) => FreeFloor::Off,
            Some(bytes) => FreeFloor::Bytes(bytes),
        };
        self
    }

    pub fn has_free_floor(&self) -> bool {
        self.free_floor != FreeFloor::Off
    }

    /// True when storing `incoming` more bytes would leave the volume under its free-space floor.
    pub fn below_free_floor(&self, incoming: u64, pending: u64) -> bool {
        let Some(disk) = crate::capacity::host::disk_bytes(&self.attachments_dir) else {
            return false;
        };
        self.floor_breached(disk, incoming, pending)
    }

    /// [`below_free_floor`](Self::below_free_floor) for a given `(free, total)` figure of the volume.
    fn floor_breached(&self, (free, total): (u64, u64), incoming: u64, pending: u64) -> bool {
        let floor = match self.free_floor {
            FreeFloor::Off => return false,
            FreeFloor::Auto => (total / 50).max(AUTO_FREE_FLOOR_MIN_BYTES),
            FreeFloor::Bytes(bytes) => bytes,
        };
        free.saturating_sub(pending) < floor.saturating_add(incoming)
    }

    /// Held across a ceiling check and the step that makes it count.
    pub async fn admission_gate(&self) -> tokio::sync::MutexGuard<'_, ()> {
        self.admission.lock().await
    }

    /// Holds `stored` bytes against the ceiling, and the `unwritten` ones of them against the
    /// free-space floor, until the returned guard drops.
    pub fn reserve(&self, stored: u64, unwritten: u64) -> Reservation {
        Reservation::new(self.held.clone(), stored, unwritten)
    }

    /// Reservations plus open resumable sessions other than `exclude`.
    pub async fn pending_bytes(
        &self,
        exclude: Option<Uuid>,
        now_ms: i64,
    ) -> std::io::Result<Reserved> {
        let sessions = self.uploads.reserved_bytes(exclude, now_ms).await?;
        let (stored, unwritten) = self.held.bytes();
        Ok(sessions.with(stored, unwritten))
    }

    /// Whether any upload holds room right now: a request streaming one, or a session still
    /// receiving parts.
    pub async fn uploads_in_progress(&self) -> io::Result<bool> {
        Ok(self
            .pending_bytes(None, crate::store::now_ms())
            .await?
            .declared
            > 0)
    }

    /// Overrides the total upload time, so a test of the cut need not wait
    /// half an hour.
    pub fn with_upload_timeout(mut self, upload_timeout: Duration) -> Self {
        self.upload_timeout = upload_timeout;
        self
    }

    pub fn upload_timeout(&self) -> Duration {
        self.upload_timeout
    }

    /// Resumable upload sessions; see [`upload_session`].
    pub fn uploads(&self) -> &Uploads {
        &self.uploads
    }

    /// Serializes placing bytes with their row against releasing them; see
    /// `crate::blobs` for why both sides must hold it.
    pub async fn blob_guard(&self) -> tokio::sync::OwnedMutexGuard<()> {
        self.blobs.clone().lock_owned().await
    }

    /// Serializes changing a profile picture's file with its row; see `crate::profile_sweep`.
    pub async fn profile_guard(&self) -> tokio::sync::OwnedMutexGuard<()> {
        self.profile_pictures.clone().lock_owned().await
    }

    /// Every file in the avatars directory with when it was last written.
    pub async fn profile_files(&self) -> io::Result<Vec<(String, std::time::SystemTime)>> {
        listing::list_files(self.avatars_dir.clone()).await
    }

    /// Removes one file of the avatars directory by name, with the row of the picture it held.
    pub async fn remove_profile_file(&self, name: &str) -> io::Result<()> {
        if name.contains('/') || name.starts_with("..") {
            return Err(io::Error::other("not a profile file name"));
        }
        remove(self.avatars_dir.join(name)).await?;
        if name.starts_with('.') {
            return Ok(());
        }
        self.forget_profile(name.strip_suffix(blob_store::SEALED_SUFFIX).unwrap_or(name))
            .await
    }

    /// Every file in the attachments directory with when it was last
    /// written, for the leak scan in `crate::blobs`.
    pub async fn attachment_files(&self) -> io::Result<Vec<(String, std::time::SystemTime)>> {
        listing::list_files(self.attachments_dir.clone()).await
    }

    /// Removes a leftover temp file by name; anything else is refused.
    pub async fn remove_temp_file(&self, name: &str) -> io::Result<()> {
        if !name.starts_with(".tmp-") || name.contains('/') {
            return Err(io::Error::other("not a temp file name"));
        }
        remove(self.attachments_dir.join(name)).await
    }

    /// Streams `body` to a temp file under the attachments directory, hashing
    /// it as it goes and refusing at `max_bytes` so an oversized upload is
    /// abandoned mid-stream rather than buffered whole in memory - the whole
    /// point of this path over `write_attachment`, which takes a `Vec` the
    /// caller already holds.
    ///
    /// The returned [`PendingAttachment`] carries the temp file, its
    /// content-hash id, its byte count, and a `SNIFF_PREFIX_BYTES` prefix for
    /// the caller to decide the content type from - a stream already written to
    /// disk cannot be re-read to sniff. The caller then
    /// [`commit`](PendingAttachment::commit)s or
    /// [`abandon`](PendingAttachment::abandon)s it; dropping it uncommitted
    /// removes the temp file, so any refusal past this point leaves nothing on
    /// disk, the same guarantee the size and ceiling checks upstream already
    /// promise.
    ///
    /// Generic over the chunk type so this module keeps no dependency on axum's
    /// body types; the HTTP layer passes its request body's data stream. The
    /// streaming machinery lives in [`stream`].
    pub async fn stream_attachment<S, B, E>(
        &self,
        body: S,
        max_bytes: u64,
    ) -> Result<PendingAttachment, StreamError>
    where
        S: Stream<Item = Result<B, E>>,
        B: AsRef<[u8]>,
    {
        stream::stream_attachment(
            &self.attachments_dir,
            &self.sealing,
            &self.ledger,
            body,
            max_bytes,
        )
        .await
    }
}

/// Deletes a file, treating "already gone" as success: both the orphan sweep
/// and a message delete's attachment release call this for content that may
/// already have been cleaned up by a previous, interrupted attempt.
async fn remove(path: PathBuf) -> io::Result<()> {
    tokio::task::spawn_blocking(move || match std::fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(e) => Err(e),
    })
    .await
    .unwrap_or_else(|e| Err(io::Error::other(e)))
}

#[cfg(test)]
mod free_floor_tests {
    use super::*;

    const GIB: u64 = 1 << 30;

    fn media_with_floor(bytes: u64) -> Media {
        Media::for_tests().with_min_free_bytes(Some(bytes))
    }

    #[test]
    fn only_bytes_not_yet_written_count_against_the_floor() {
        let media = media_with_floor(2 * GIB);
        let volume = (3 * GIB, 100 * GIB);
        assert!(media.floor_breached(volume, GIB + 1, 0));
        assert!(!media.floor_breached(volume, 0, 0));
        assert!(!media.floor_breached(volume, GIB / 2, 0));
    }

    #[test]
    fn what_open_sessions_still_have_to_write_is_what_the_floor_subtracts() {
        let media = media_with_floor(2 * GIB);
        let volume = (2_600_000_000, 100 * GIB);
        assert!(media.floor_breached(volume, 0, GIB));
        assert!(!media.floor_breached(volume, 0, 100_000_000));
    }

    #[tokio::test]
    async fn a_held_file_already_on_the_volume_is_not_charged_to_the_floor_again() {
        let media = media_with_floor(2 * GIB);
        let received = media.reserve(GIB, 0);
        let coming = media.reserve(30, 20);
        let pending = media.pending_bytes(None, 0).await.unwrap();
        assert_eq!((pending.declared, pending.unwritten), (GIB + 30, 20));
        drop((received, coming));
        let pending = media.pending_bytes(None, 0).await.unwrap();
        assert_eq!((pending.declared, pending.unwritten), (0, 0));
    }

    #[test]
    fn a_floor_that_is_off_never_refuses() {
        let media = Media::for_tests().with_min_free_bytes(Some(0));
        assert!(!media.floor_breached((0, GIB), GIB, GIB));
    }
}

#[cfg(test)]
mod temp_root_tests {
    use super::*;

    /// The builder exists so a test needing a smaller ceiling can still start
    /// from [`Media::for_tests`] and keep this guard. Reaching for
    /// [`Media::new`] instead is how the attachment fixture came to leave one
    /// directory per test on a shared 16 GiB tmpfs.
    #[test]
    fn overriding_the_upload_ceiling_keeps_the_temp_guard() {
        let media = Media::for_tests().with_attachment_max(4096);
        let root = media.attachments_dir.parent().unwrap().to_path_buf();
        assert_eq!(media.max_attachment_bytes(), 4096);
        assert!(root.exists(), "the root exists while a handle is held");

        drop(media);
        assert!(!root.exists(), "a ceiling override must not drop the guard");
    }

    #[test]
    fn a_test_media_root_is_removed_when_the_last_clone_drops() {
        let media = Media::for_tests();
        let root = media.attachments_dir.parent().unwrap().to_path_buf();
        assert!(root.exists(), "the root exists while a handle is held");

        let clone = media.clone();
        drop(media);
        assert!(root.exists(), "a surviving clone keeps the root alive");

        drop(clone);
        assert!(!root.exists(), "the last drop removes the root");
    }
}
