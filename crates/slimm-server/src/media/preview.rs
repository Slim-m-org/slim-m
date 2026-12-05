// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Bounded-size previews of still images, derived once from the stored bytes.
//!
//! An attachment is content addressed and immutable, so a preview never goes
//! stale: it is written next to the blob on first request and removed with it.
//! Decoding is the one place the server holds a whole raster in memory, so
//! [`Previews`] admits a single generation at a time and refuses pictures too big to decode.
//! A picture that animates gets a first-frame still at each bucket instead.

use std::io;
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;

use tokio::sync::{OwnedSemaphorePermit, Semaphore};

use super::Media;
use super::blob_store::{BlobRef, OwnedName, Sealing};
use super::image_header::ImageHeader;
use super::memory_budget::MemoryBudget;
pub use super::preview_derive::Variant;
use super::preview_derive::{decode_estimate, derive_many, derive_one, probe_header, variant_of};
use crate::http::panic_guard::{Panicked, spawn_blocking_contained};

/// Longest-side widths a preview may be asked for. Bucketing bounds the files kept per attachment.
pub const BUCKETS: [u32; 3] = [320, 640, 1280];

/// Uploads waiting to be previewed ahead of any request; past this the rest are left to be derived on demand.
const MAX_PREWARM_QUEUE: usize = 8;

/// How long a preview waits for decode memory while holding the gate; a refused one is served as the original.
const ADMIT_WAIT: Duration = Duration::from_secs(2);

/// The bucket used when a caller does not name one.
pub const DEFAULT_BUCKET: u32 = 640;

/// What a preview request resolves to.
#[derive(Debug)]
pub enum Preview {
    /// Serve the stored original: animated, too big to decode, or no smaller as a preview.
    Original,
    /// Serve the original this time only: there is no memory to derive the preview right now.
    Deferred,
    /// Serve this derived blob.
    Derived(BlobRef),
}

/// Where previews live and the gate that bounds decode memory.
#[derive(Debug, Clone)]
pub struct Previews {
    dir: PathBuf,
    gate: Arc<Semaphore>,
    prewarming: Arc<AtomicUsize>,
    /// The process-wide memory budget compression draws on too.
    budget: MemoryBudget,
    admit_wait: Duration,
    sealing: Sealing,
}

impl Media {
    /// Starts deriving the previews of a stored upload when it is a still picture they apply to.
    pub fn prewarm_preview(&self, hex: &str, content_type: &str) {
        if matches!(
            content_type,
            "image/jpeg" | "image/png" | "image/webp" | "image/gif"
        ) {
            self.previews
                .prewarm(hex.to_owned(), self.attachment_blob(hex));
        }
    }
}

/// The bucket a requested width rounds up to, or the largest when it exceeds them all.
pub fn bucket_for(width: u32) -> u32 {
    BUCKETS
        .into_iter()
        .find(|bucket| width <= *bucket)
        .unwrap_or(BUCKETS[BUCKETS.len() - 1])
}

impl Previews {
    pub(super) fn new(dir: PathBuf, budget: MemoryBudget) -> Self {
        Self {
            dir,
            gate: Arc::new(Semaphore::new(1)),
            prewarming: Arc::new(AtomicUsize::new(0)),
            budget,
            admit_wait: ADMIT_WAIT,
            sealing: Sealing::default(),
        }
    }

    pub(super) fn use_budget(&mut self, budget: MemoryBudget) {
        self.budget = budget;
    }

    pub(super) fn use_sealing(&mut self, sealing: Sealing) {
        self.sealing = sealing;
    }

    /// Memory for decoding `original`, held until dropped. `Ok(None)` when the file will not be decoded;
    /// `Err` when no room opens soon, so the original is the answer. The wait is short: the caller holds the gate.
    async fn reserve(
        &self,
        original: &BlobRef,
        variant: Variant,
    ) -> Result<Option<OwnedSemaphorePermit>, ()> {
        let Some(estimate) = decode_estimate(original, variant).await else {
            return Ok(None);
        };
        self.budget
            .admit_within(estimate, self.admit_wait)
            .await
            .map(Some)
            .ok_or(())
    }

    fn blob(&self, hex: &str, variant: Variant, bucket: u32) -> BlobRef {
        let name = OwnedName::content(hex, &format!(".{}{bucket}", variant.tag()));
        BlobRef::new(self.dir.clone(), name, self.sealing.clone())
    }

    /// The variant a request for a still should be answered with: the first frame of a picture
    /// that animates, the ordinary preview of any other.
    pub async fn variant_for(&self, original: &BlobRef) -> Variant {
        variant_of(original).await
    }

    /// `original`'s header as a preview is planned from it; `None` means a still request gets the original.
    pub async fn header_for(&self, original: &BlobRef) -> Option<ImageHeader> {
        probe_header(original).await
    }

    /// Resolves the preview of `original` at `bucket`, generating it on first use.
    ///
    /// An empty derived file records that the original is the answer, so a
    /// picture that cannot or need not shrink is judged once, not per request.
    pub async fn resolve(
        &self,
        hex: &str,
        original: &BlobRef,
        bucket: u32,
        variant: Variant,
    ) -> io::Result<Preview> {
        let derive = move |original: &BlobRef, bucket| derive_one(original, variant, bucket);
        self.resolve_with(hex, original, bucket, variant, derive)
            .await
    }

    /// The permit moves into the blocking task, so a cancelled request cannot free the gate
    /// while its decode is still running.
    async fn resolve_with<F>(
        &self,
        hex: &str,
        original: &BlobRef,
        bucket: u32,
        variant: Variant,
        derive: F,
    ) -> io::Result<Preview>
    where
        F: FnOnce(&BlobRef, u32) -> io::Result<Option<Vec<u8>>> + Send + 'static,
    {
        let target = self.blob(hex, variant, bucket);
        if let Some(found) = existing_or_heal(&target, hex).await? {
            return Ok(found);
        }
        let permit = Arc::clone(&self.gate)
            .acquire_owned()
            .await
            .map_err(io::Error::other)?;
        if let Some(found) = existing_or_heal(&target, hex).await? {
            return Ok(found);
        }
        let Ok(memory) = self.reserve(original, variant).await else {
            return Ok(Preview::Deferred);
        };
        let original = original.clone();
        let recorded = target.clone();
        match spawn_blocking_contained(move || {
            let _permit = (permit, memory);
            let derived = derive(&original, bucket)?;
            target.write_sync(derived.as_deref().unwrap_or_default())?;
            Ok(derived.map_or(Preview::Original, |_| Preview::Derived(target)))
        })
        .await
        {
            Ok(done) => done,
            Err(Panicked) => {
                record_undecodable(vec![recorded]).await;
                Ok(Preview::Original)
            }
        }
    }

    /// Derives every bucket of a just-uploaded picture from one decode, in the background.
    ///
    /// The first viewer of a photo then finds its preview waiting instead of queueing behind a
    /// decode, and the gate still admits one raster at a time. A backlog past
    /// [`MAX_PREWARM_QUEUE`] is skipped, since those pictures are derived when first requested.
    pub fn prewarm(&self, hex: String, original: BlobRef) {
        if self.prewarming.fetch_add(1, Ordering::AcqRel) >= MAX_PREWARM_QUEUE {
            self.prewarming.fetch_sub(1, Ordering::AcqRel);
            return;
        }
        let previews = self.clone();
        tokio::spawn(async move {
            if let Err(err) = previews.fill_buckets(&hex, &original).await {
                tracing::warn!(error = %err, attachment = %hex, "could not prewarm attachment previews");
            }
            previews.prewarming.fetch_sub(1, Ordering::AcqRel);
        });
    }

    async fn fill_buckets(&self, hex: &str, original: &BlobRef) -> io::Result<()> {
        let permit = Arc::clone(&self.gate)
            .acquire_owned()
            .await
            .map_err(io::Error::other)?;
        let variant = variant_of(original).await;
        let mut missing = Vec::new();
        for bucket in BUCKETS {
            if existing(&self.blob(hex, variant, bucket)).await?.is_none() {
                missing.push(bucket);
            }
        }
        if missing.is_empty() {
            return Ok(());
        }
        let Ok(memory) = self.reserve(original, variant).await else {
            return Ok(());
        };
        let original = original.clone();
        let targets: Vec<(u32, BlobRef)> = missing
            .into_iter()
            .map(|bucket| (bucket, self.blob(hex, variant, bucket)))
            .collect();
        let recorded: Vec<BlobRef> = targets.iter().map(|(_, target)| target.clone()).collect();
        match spawn_blocking_contained(move || {
            let _permit = (permit, memory);
            let buckets: Vec<u32> = targets.iter().map(|(bucket, _)| *bucket).collect();
            let derived = derive_many(&original, variant, &buckets)?;
            for ((_, target), bytes) in targets.iter().zip(derived) {
                target.write_sync(bytes.as_deref().unwrap_or_default())?;
            }
            Ok(())
        })
        .await
        {
            Ok(done) => done,
            Err(Panicked) => {
                record_undecodable(recorded).await;
                Ok(())
            }
        }
    }

    /// Removes every preview of `hex`, by name: the directory holds every attachment's previews, so it is never listed here.
    pub async fn delete(&self, hex: &str) -> io::Result<()> {
        let blobs: Vec<BlobRef> = Variant::ALL
            .into_iter()
            .flat_map(|variant| BUCKETS.map(|bucket| self.blob(hex, variant, bucket)))
            .collect();
        tokio::task::spawn_blocking(move || blobs.iter().try_for_each(BlobRef::remove_sync))
            .await
            .unwrap_or_else(|e| Err(io::Error::other(e)))
    }

    /// Every preview file name with when it was last written, for the leak scan.
    pub async fn files(&self) -> io::Result<Vec<(String, std::time::SystemTime)>> {
        let dir = self.dir.clone();
        tokio::task::spawn_blocking(move || written_times(std::fs::read_dir(dir)?))
            .await
            .unwrap_or_else(|e| Err(io::Error::other(e)))
    }

    pub async fn remove_file(&self, name: &str) -> io::Result<()> {
        if name.contains('/') {
            return Err(io::Error::other("not a preview file name"));
        }
        let path = self.dir.join(name);
        tokio::task::spawn_blocking(move || std::fs::remove_file(path))
            .await
            .unwrap_or_else(|e| Err(io::Error::other(e)))
    }
}

/// Each entry's name and last write. An entry gone by the time it is read is left out: a temp
/// file is renamed into place while the directory is being listed, and that is not a failure.
fn written_times(
    entries: impl Iterator<Item = io::Result<std::fs::DirEntry>>,
) -> io::Result<Vec<(String, std::time::SystemTime)>> {
    let mut files = Vec::new();
    for entry in entries {
        let entry = entry?;
        let Some(name) = entry.file_name().to_str().map(str::to_owned) else {
            continue;
        };
        match entry.metadata() {
            Ok(meta) => files.push((name, meta.modified()?)),
            Err(e) if e.kind() == io::ErrorKind::NotFound => {}
            Err(e) => return Err(e),
        }
    }
    Ok(files)
}

/// [`existing`], except a derived file that fails authentication is logged and removed, so the
/// caller derives it again.
async fn existing_or_heal(blob: &BlobRef, hex: &str) -> io::Result<Option<Preview>> {
    match existing(blob).await {
        Err(err) if err.kind() == io::ErrorKind::InvalidData => {
            tracing::warn!(attachment = %hex, %err, "a derived preview is damaged and will be derived again");
            let damaged = blob.clone();
            tokio::task::spawn_blocking(move || damaged.remove_sync())
                .await
                .unwrap_or_else(|e| Err(io::Error::other(e)))?;
            Ok(None)
        }
        other => other,
    }
}

async fn existing(blob: &BlobRef) -> io::Result<Option<Preview>> {
    let opened = blob.clone();
    let len = tokio::task::spawn_blocking(move || {
        let file = opened.open_sync()?;
        file.verify()?;
        Ok(file.len())
    })
    .await
    .unwrap_or_else(|e| Err(io::Error::other(e)));
    match len {
        Ok(0) => Ok(Some(Preview::Original)),
        Ok(_) => Ok(Some(Preview::Derived(blob.clone()))),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e),
    }
}

/// Writes the empty file that makes the original the answer, so a picture whose decode
/// panicked is not decoded again by the next request.
async fn record_undecodable(targets: Vec<BlobRef>) {
    let written = tokio::task::spawn_blocking(move || {
        targets.iter().try_for_each(|target| target.write_sync(&[]))
    })
    .await;
    if !matches!(written, Ok(Ok(()))) {
        tracing::warn!("could not record that a picture cannot be previewed");
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::media::Media;
    use image::ExtendedColorType;
    use image::codecs::jpeg::JpegEncoder;

    fn nowhere() -> BlobRef {
        BlobRef::new(
            PathBuf::from("x"),
            OwnedName::named("x"),
            Sealing::default(),
        )
    }

    fn big_jpeg() -> Vec<u8> {
        let img = image::RgbImage::from_fn(1600, 1200, |x, y| {
            image::Rgb([(x ^ y) as u8, (x * 3) as u8, (y * 7) as u8])
        });
        let mut out = Vec::new();
        JpegEncoder::new_with_quality(&mut out, 95)
            .encode(img.as_raw(), 1600, 1200, ExtendedColorType::Rgb8)
            .unwrap();
        out
    }

    #[tokio::test]
    async fn a_cancelled_request_keeps_the_gate_until_its_decode_finishes() {
        let previews = Previews::new(
            std::env::temp_dir().join(format!("slimm-preview-{}", uuid::Uuid::now_v7())),
            MemoryBudget::for_limit(None),
        );
        std::fs::create_dir_all(&previews.dir).unwrap();
        let (started_tx, started_rx) = std::sync::mpsc::channel();
        let (release_tx, release_rx) = std::sync::mpsc::channel::<()>();

        let first = previews.clone();
        let request = tokio::spawn(async move {
            first
                .resolve_with("aa", &nowhere(), 320, Variant::Preview, move |_, _| {
                    started_tx.send(()).unwrap();
                    release_rx.recv().unwrap();
                    Ok(None)
                })
                .await
        });
        tokio::task::spawn_blocking(move || started_rx.recv().unwrap())
            .await
            .unwrap();
        request.abort();
        let _ = request.await;

        assert_eq!(
            previews.gate.available_permits(),
            0,
            "the decode still holds the gate"
        );
        release_tx.send(()).unwrap();
        let _free =
            tokio::time::timeout(std::time::Duration::from_secs(5), previews.gate.acquire())
                .await
                .expect("the gate frees once the decode ends")
                .unwrap();
        std::fs::remove_dir_all(&previews.dir).unwrap();
    }

    #[tokio::test]
    async fn a_decoder_panic_answers_the_original_and_is_not_decoded_again() {
        crate::http::panic_guard::install_hook();
        let previews = Previews::new(
            std::env::temp_dir().join(format!("slimm-preview-{}", uuid::Uuid::now_v7())),
            MemoryBudget::for_limit(None),
        );
        std::fs::create_dir_all(&previews.dir).unwrap();
        let derive = |_: &BlobRef, _| -> io::Result<Option<Vec<u8>>> { panic!("decoder bug") };

        let first = previews
            .resolve_with("ee", &nowhere(), 320, Variant::Preview, derive)
            .await
            .unwrap();
        let again = previews
            .resolve_with("ee", &nowhere(), 320, Variant::Preview, |_, _| {
                Err(io::Error::other("decoded a second time"))
            })
            .await
            .unwrap();

        assert!(matches!(first, Preview::Original));
        assert!(matches!(again, Preview::Original));
        std::fs::remove_dir_all(&previews.dir).unwrap();
    }

    #[tokio::test]
    async fn a_busy_budget_does_not_stall_the_requests_queued_on_the_gate() {
        let media = Media::for_tests();
        let hex = "cd".repeat(32);
        media.write_attachment(&hex, big_jpeg()).await.unwrap();
        let budget = MemoryBudget::new(32 << 20, Duration::from_secs(30));
        let _compressing = budget.admit(32 << 20).await.unwrap();
        let mut previews = Previews::new(media.previews().dir.clone(), budget);
        previews.admit_wait = Duration::from_millis(50);

        let requests: Vec<_> = (0..3)
            .map(|bucket| {
                let previews = previews.clone();
                let original = media.attachment_blob(&hex);
                let hex = hex.clone();
                tokio::spawn(async move {
                    let derive = |_: &BlobRef, _| Err(io::Error::other("decoded without room"));
                    previews
                        .resolve_with(&hex, &original, BUCKETS[bucket], Variant::Preview, derive)
                        .await
                })
            })
            .collect();

        for request in requests {
            let resolved = tokio::time::timeout(Duration::from_secs(5), request)
                .await
                .expect("a request is not held behind the budget's own wait")
                .unwrap()
                .unwrap();
            assert!(matches!(resolved, Preview::Deferred));
        }
        assert!(
            previews.files().await.unwrap().is_empty(),
            "a refusal is not remembered as the answer"
        );
    }

    #[test]
    fn widths_round_up_to_a_bucket_and_cap_at_the_largest() {
        assert_eq!(bucket_for(1), 320);
        assert_eq!(bucket_for(321), 640);
        assert_eq!(bucket_for(641), 1280);
        assert_eq!(bucket_for(u32::MAX), 1280);
    }

    #[tokio::test]
    async fn deleting_an_attachment_removes_its_previews() {
        let media = Media::for_tests();
        let hex = "ab".repeat(32);
        media.write_attachment(&hex, big_jpeg()).await.unwrap();
        let resolved = media
            .previews()
            .resolve(&hex, &media.attachment_blob(&hex), 640, Variant::Preview)
            .await
            .unwrap();
        assert!(matches!(resolved, Preview::Derived(_)));
        assert_eq!(media.previews().files().await.unwrap().len(), 1);

        media.delete_attachment(&hex).await.unwrap();

        assert!(media.previews().files().await.unwrap().is_empty());
    }

    #[tokio::test]
    async fn deleting_previews_names_the_files_instead_of_listing_the_directory() {
        let media = Media::for_tests();
        let hex = "ab".repeat(32);
        let dir = media.previews().dir.clone();
        let decoy = dir.join(format!("{hex}.unlisted"));
        std::fs::write(&decoy, b"x").unwrap();
        std::fs::write(dir.join(format!("{hex}.320")), b"x").unwrap();
        std::fs::write(dir.join(format!("{hex}.still.1280")), b"x").unwrap();

        media.previews().delete(&hex).await.unwrap();

        assert_eq!(media.previews().files().await.unwrap().len(), 1);
        assert!(
            decoy.exists(),
            "a name no variant produces is not scanned for"
        );
    }

    #[test]
    fn a_file_renamed_away_between_listing_and_reading_it_is_left_out() {
        let media = Media::for_tests();
        let dir = media.previews().dir.clone();
        let temp = dir.join(".tmp-being-written");
        std::fs::write(&temp, b"x").unwrap();
        std::fs::write(dir.join(format!("{}.320", "ab".repeat(32))), b"x").unwrap();
        let listed: Vec<_> = std::fs::read_dir(&dir).unwrap().collect();

        std::fs::rename(&temp, dir.join(format!("{}.640", "ab".repeat(32)))).unwrap();

        let names: Vec<String> = written_times(listed.into_iter())
            .expect("a vanished temp file does not fail the listing")
            .into_iter()
            .map(|(name, _)| name)
            .collect();
        assert_eq!(names, [format!("{}.320", "ab".repeat(32))]);
    }
}
