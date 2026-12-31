// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Seals the blobs stored before sealing was on: attachments and kept originals newest first,
//! then profile pictures.
//!
//! It runs only while sealing is on, throttled to a byte rate, and stands aside while an upload
//! is in progress. Before each batch it reads the backup's last status and pauses while the
//! backup target lacks room for a second copy of the media still stored plain, since the mirror
//! keeps the plain copies until the snapshots naming them expire. A status too old to trust holds
//! nothing back, and the admin monitor raises an alert for as long as the pause lasts. Each blob
//! is sealed beside its plain copy and recorded before the plain copy goes, so readers and
//! backups never miss it; its plain previews are dropped to be derived again, sealed.

use std::collections::{HashMap, HashSet};
use std::time::{Duration, Instant};

use crate::admin_alerts::backup_status::BackupReport;
use crate::media::originals::{ORIGINAL_SUFFIX, SMALL_SUFFIX};
use crate::media::{self, Media};
use crate::media::{Checked, Resealed};
use crate::store::{self, Store};

/// Attachments read per batch.
const BATCH: i64 = 64;
/// How long the sweep rests when it has nothing to do or is paused.
const REST: Duration = Duration::from_secs(5 * 60);
/// The wait after a blob first fails to seal; it doubles with each failure up to [`RETRY_MAX`].
const RETRY_BASE: Duration = Duration::from_secs(60);
const RETRY_MAX: Duration = Duration::from_secs(60 * 60);

/// How fast the sweep may seal, and where the backup's status is.
#[derive(Debug, Clone)]
pub struct SweepSettings {
    pub bytes_per_sec: u64,
    pub backup_status_dir: Option<String>,
}

/// What one pass did.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PassOutcome {
    /// Sealing is off.
    Off,
    /// An upload is in progress.
    PausedForUploads,
    /// The backup target has `free` bytes and needs `needed` for another full copy.
    PausedForBackupRoom { free: u64, needed: u64 },
    /// Sealed `blobs` blobs holding `bytes` plaintext bytes; more may remain. `failed` blobs and
    /// profile files could not be sealed and wait out a backoff.
    Sealed {
        blobs: usize,
        bytes: u64,
        failed: usize,
    },
    /// Nothing is left to seal.
    Done,
}

type BlobKey = (Vec<u8>, bool);

/// The sweep's memory between passes: blobs it found no plain copy of, so they are not retried,
/// and blobs that failed, retried after a backoff.
#[derive(Debug, Default)]
pub struct SweepState {
    skipped: HashSet<BlobKey>,
    failed: HashMap<BlobKey, Failure>,
    profile_failures: usize,
    reconciled_at: Option<Instant>,
}

#[derive(Debug)]
struct Failure {
    attempts: u32,
    retry_at: Instant,
}

impl SweepState {
    fn fail(&mut self, key: BlobKey) {
        let attempts = self.failed.get(&key).map_or(1, |f| f.attempts + 1);
        let wait = RETRY_BASE
            .saturating_mul(1 << (attempts - 1).min(16))
            .min(RETRY_MAX);
        let retry_at = Instant::now() + wait;
        self.failed.insert(key, Failure { attempts, retry_at });
    }

    fn waiting(&self, key: &BlobKey) -> bool {
        self.failed
            .get(key)
            .is_some_and(|failure| failure.retry_at > Instant::now())
    }

    fn failing(&self) -> usize {
        self.failed.len() + self.profile_failures
    }
}

/// One batch of the sweep, callable without the timer.
pub async fn run_blob_seal_pass(
    store: &Store,
    media: &Media,
    settings: &SweepSettings,
    state: &mut SweepState,
) -> anyhow::Result<PassOutcome> {
    if let Some(paused) = paused(store, media, settings).await? {
        return Ok(paused);
    }
    if state.reconciled_at.is_none_or(|at| at.elapsed() >= REST) {
        drop_plain_duplicates(store, media).await;
        state.reconciled_at = Some(Instant::now());
    }
    let limit = BATCH + i64::try_from(state.skipped.len() + state.failed.len())?;
    let mut work: Vec<BlobKey> = Vec::new();
    for (sha256, attachment, original) in store.unsealed_attachments(limit).await? {
        for (wanted, is_original) in [(attachment, false), (original, true)] {
            let key = (sha256.clone(), is_original);
            if wanted && !state.skipped.contains(&key) && !state.waiting(&key) {
                work.push(key);
            }
        }
    }
    let (mut blobs, mut bytes) = (0, 0);
    for key in work.into_iter().take(BATCH as usize) {
        if media.uploads_in_progress().await? {
            break;
        }
        match seal_one(store, media, &key).await {
            Ok(Some(sealed)) => {
                state.failed.remove(&key);
                blobs += 1;
                bytes += sealed;
                throttle(sealed, settings.bytes_per_sec).await;
            }
            Ok(None) => {
                state.skipped.insert(key);
            }
            Err(err) => {
                tracing::warn!(error = %err, attachment = %media::to_hex(&key.0), "could not seal a stored blob; it is retried after a backoff");
                state.fail(key);
            }
        }
    }
    state.profile_failures = seal_profile_files(media).await;
    let failed = state.failing();
    if blobs == 0 && failed == 0 {
        return Ok(PassOutcome::Done);
    }
    Ok(PassOutcome::Sealed {
        blobs,
        bytes,
        failed,
    })
}

async fn seal_one(
    store: &Store,
    media: &Media,
    (sha256, original): &BlobKey,
) -> anyhow::Result<Option<u64>> {
    let hex = media::to_hex(sha256);
    let Some(size) = recorded_size(store, sha256, *original).await? else {
        return Ok(None);
    };
    match media.seal_checked_blob(&hex, *original, size).await? {
        Checked::Sealed(sealed) => {
            if sealed.is_some() {
                media.previews().delete(&hex).await?;
            }
            Ok(sealed)
        }
        Checked::Damaged { aside } => {
            tracing::error!(attachment = %hex, original, file = %aside, "a plain copy is not the content its row records; it is no longer served and was sealed aside for the operator (docs/OPERATING.md)");
            Ok(None)
        }
    }
}

/// The size the attachment's row records for its bytes, or for its kept original.
pub(crate) async fn recorded_size(
    store: &Store,
    sha256: &[u8],
    original: bool,
) -> anyhow::Result<Option<u64>> {
    let Some(summary) = store.attachment_summary(sha256).await? else {
        return Ok(None);
    };
    let size = if original {
        summary.original.map(|kept| kept.size)
    } else {
        Some(summary.size)
    };
    Ok(size.and_then(|size| u64::try_from(size).ok()))
}

/// Removes each plain content file whose sealed copy is recorded and opens end to end: a
/// re-upload while sealing could not run leaves one beside the sealed blob. A plain copy whose
/// recorded sealed copy is missing or damaged is sealed again instead.
async fn drop_plain_duplicates(store: &Store, media: &Media) {
    let Ok(files) = media.attachment_files().await else {
        return;
    };
    for (name, _) in files {
        let suffix = [ORIGINAL_SUFFIX, SMALL_SUFFIX]
            .into_iter()
            .find(|suffix| name.ends_with(suffix))
            .unwrap_or_default();
        let hex = &name[..name.len() - suffix.len()];
        let lowercase_hex = hex
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b));
        let Some(sha256) = media::from_hex(hex).filter(|_| hex.len() == 64 && lowercase_hex) else {
            continue;
        };
        let recorded = store.has_sealed_blob(&sha256, suffix).await;
        // What a smaller file took the place of has no size to be checked by; the leak scan has it.
        let is_replaced =
            suffix.is_empty() && !matches!(store.is_stored_small(&sha256).await, Ok(false));
        if is_replaced || !matches!(recorded, Ok(true)) {
            continue;
        }
        match media.remove_plain_duplicate(hex, suffix).await {
            Ok(true) => {
                tracing::info!(attachment = %hex, "removed a plain duplicate of a sealed blob")
            }
            Ok(false) => heal_plain_twin(store, media, &sha256, suffix).await,
            Err(err) => {
                tracing::warn!(error = %err, attachment = %hex, "could not remove a plain duplicate of a sealed blob")
            }
        }
    }
}

/// Seals a plain copy whose recorded sealed copy is missing or damaged, since it is the only one.
async fn heal_plain_twin(store: &Store, media: &Media, sha256: &[u8], suffix: &str) {
    let hex = media::to_hex(sha256);
    let original = suffix == ORIGINAL_SUFFIX;
    let size = match recorded_size(store, sha256, original).await {
        Ok(Some(size)) => size,
        Ok(None) => return,
        Err(err) => {
            tracing::warn!(error = %err, attachment = %hex, "could not read the size a plain copy should be");
            return;
        }
    };
    match media.reseal_plain_twin(&hex, suffix, size).await {
        Ok(Resealed::Yes) => {
            tracing::info!(attachment = %hex, "resealed a plain copy whose sealed copy was lost")
        }
        Ok(Resealed::Mismatch { aside }) => {
            tracing::error!(attachment = %hex, suffix, file = %aside, "a plain copy is not the content its row records and its sealed copy is lost; it is no longer served and was sealed aside for the operator (docs/OPERATING.md)")
        }
        Ok(Resealed::No) => {}
        Err(err) => {
            tracing::warn!(error = %err, attachment = %hex, "could not reseal a plain copy")
        }
    }
}

async fn paused(
    store: &Store,
    media: &Media,
    settings: &SweepSettings,
) -> anyhow::Result<Option<PassOutcome>> {
    if !media.sealing().enabled() {
        return Ok(Some(PassOutcome::Off));
    }
    if media.uploads_in_progress().await? {
        return Ok(Some(PassOutcome::PausedForUploads));
    }
    let report = BackupReport::read(settings.backup_status_dir.as_deref());
    Ok(backup_room_shortfall(store, &report, store::now_ms())
        .await?
        .map(|(free, needed)| PassOutcome::PausedForBackupRoom { free, needed }))
}

/// `(free, needed)` while the backup target, by a report recent enough to trust, has less room
/// than the media still stored plain, which the mirror would keep beside the sealed copies.
pub async fn backup_room_shortfall(
    store: &Store,
    report: &BackupReport,
    now_ms: i64,
) -> anyhow::Result<Option<(u64, u64)>> {
    let Some(free) = report.fresh_target_free_bytes(now_ms) else {
        return Ok(None);
    };
    let free = u64::try_from(free).unwrap_or(0);
    let needed = store.unsealed_media_bytes().await?;
    Ok((free < needed).then_some((free, needed)))
}

/// Seals each plain profile file; returns how many failed, which a later pass retries.
async fn seal_profile_files(media: &Media) -> usize {
    let files = match media.profile_files().await {
        Ok(files) => files,
        Err(err) => {
            tracing::warn!(error = %err, "could not list the profile files to seal");
            return 1;
        }
    };
    let mut failed = 0;
    for (name, _) in files {
        let _guard = media.profile_guard().await;
        if let Err(err) = media.seal_profile_file(&name).await {
            tracing::warn!(error = %err, file = %name, "could not seal a profile file");
            failed += 1;
        }
    }
    failed
}

async fn throttle(bytes: u64, bytes_per_sec: u64) {
    if bytes_per_sec > 0 {
        let secs = bytes as f64 / bytes_per_sec as f64;
        tokio::time::sleep(Duration::from_secs_f64(secs)).await;
    }
}

/// Runs the sweep for as long as the server does, resting between passes with nothing to do.
pub(crate) fn spawn_blob_seal_sweep(store: Store, media: Media, settings: SweepSettings) {
    crate::blocking::detached(async move {
        let mut state = SweepState::default();
        let mut last = None;
        loop {
            let pass = crate::sleep::work::pass().await;
            let outcome = run_blob_seal_pass(&store, &media, &settings, &mut state).await;
            drop(pass);
            let rest = match &outcome {
                Ok(PassOutcome::Sealed { blobs, .. }) if *blobs > 0 => Duration::ZERO,
                _ => REST,
            };
            log_change(&outcome, &mut last);
            if !rest.is_zero() {
                tokio::time::sleep(rest).await;
            }
        }
    });
}

fn log_change(outcome: &anyhow::Result<PassOutcome>, last: &mut Option<String>) {
    let paused = matches!(outcome, Ok(PassOutcome::PausedForBackupRoom { .. }));
    let line = match outcome {
        Ok(PassOutcome::Sealed {
            blobs,
            bytes,
            failed: 0,
        }) => {
            tracing::debug!(blobs, bytes, "sealed stored blobs");
            return;
        }
        Ok(PassOutcome::Sealed { failed, .. }) => {
            format!("blob seal sweep: {failed} blobs failing to seal, retried with backoff")
        }
        Ok(PassOutcome::PausedForBackupRoom { free, needed }) => format!(
            "blob sealing paused, so media stays unencrypted at rest: the backup target has \
             {free} bytes free and needs {needed} for the sealed copies it will mirror beside \
             the plain ones"
        ),
        Ok(other) => format!("blob seal sweep: {other:?}"),
        Err(err) => format!("blob seal sweep failed: {err}"),
    };
    if last.as_deref() != Some(line.as_str()) {
        if paused {
            tracing::warn!(at = store::now_ms(), "{line}");
        } else {
            tracing::info!(at = store::now_ms(), "{line}");
        }
        *last = Some(line);
    }
}
