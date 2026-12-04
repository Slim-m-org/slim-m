// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Seals the blobs stored before sealing was on: attachments and kept originals newest first,
//! then profile pictures.
//!
//! It runs only while sealing is on, throttled to a byte rate, and stands aside while an upload
//! is in progress. Before each batch it reads the backup's last status and pauses while the
//! backup target lacks room for one more full copy of the media, since the mirror keeps the
//! plain copies until the snapshots naming them expire. Each blob is sealed beside its plain
//! copy and recorded before the plain copy goes, so readers and backups never miss it; its
//! plain previews are dropped to be derived again, sealed.

use std::collections::HashSet;
use std::time::Duration;

use crate::admin_alerts::backup_status::BackupReport;
use crate::media::{self, Media};
use crate::store::{self, Store};

/// Attachments read per batch.
const BATCH: i64 = 64;
/// How long the sweep rests when it has nothing to do or is paused.
const REST: Duration = Duration::from_secs(5 * 60);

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
    /// Sealed `blobs` blobs holding `bytes` plaintext bytes; more may remain.
    Sealed { blobs: usize, bytes: u64 },
    /// Nothing is left to seal.
    Done,
}

/// The sweep's memory between passes: blobs it found no plain copy of, so they are not retried.
#[derive(Debug, Default)]
pub struct SweepState {
    skipped: HashSet<(Vec<u8>, bool)>,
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
    let limit = BATCH + i64::try_from(state.skipped.len())?;
    let mut work: Vec<(Vec<u8>, bool)> = Vec::new();
    for (sha256, attachment, original) in store.unsealed_attachments(limit).await? {
        for (wanted, is_original) in [(attachment, false), (original, true)] {
            if wanted && !state.skipped.contains(&(sha256.clone(), is_original)) {
                work.push((sha256.clone(), is_original));
            }
        }
    }
    if work.is_empty() {
        seal_profile_files(media).await?;
        return Ok(PassOutcome::Done);
    }
    let (mut blobs, mut bytes) = (0, 0);
    for (sha256, original) in work.into_iter().take(BATCH as usize) {
        if media.uploads_in_progress().await? {
            break;
        }
        let hex = media::to_hex(&sha256);
        match media.seal_stored_blob(&hex, original).await? {
            Some(sealed) => {
                media.previews().delete(&hex).await?;
                blobs += 1;
                bytes += sealed;
                throttle(sealed, settings.bytes_per_sec).await;
            }
            None => {
                state.skipped.insert((sha256, original));
            }
        }
    }
    Ok(PassOutcome::Sealed { blobs, bytes })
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
    if let Some(free) = report.target_free_bytes {
        let free = u64::try_from(free).unwrap_or(0);
        let needed = store.stored_media_bytes().await?;
        if free < needed {
            return Ok(Some(PassOutcome::PausedForBackupRoom { free, needed }));
        }
    }
    Ok(None)
}

async fn seal_profile_files(media: &Media) -> anyhow::Result<()> {
    for (name, _) in media.profile_files().await? {
        let _guard = media.profile_guard().await;
        media.seal_profile_file(&name).await?;
    }
    Ok(())
}

async fn throttle(bytes: u64, bytes_per_sec: u64) {
    if bytes_per_sec > 0 {
        let secs = bytes as f64 / bytes_per_sec as f64;
        tokio::time::sleep(Duration::from_secs_f64(secs)).await;
    }
}

/// Runs the sweep for as long as the server does, resting between passes with nothing to do.
pub(crate) fn spawn_blob_seal_sweep(store: Store, media: Media, settings: SweepSettings) {
    tokio::spawn(async move {
        let mut state = SweepState::default();
        let mut last = None;
        loop {
            let outcome = run_blob_seal_pass(&store, &media, &settings, &mut state).await;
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
    let line = match outcome {
        Ok(PassOutcome::Sealed { blobs, bytes }) => {
            tracing::debug!(blobs, bytes, "sealed stored blobs");
            return;
        }
        Ok(PassOutcome::PausedForBackupRoom { free, needed }) => format!(
            "blob sealing paused: the backup target has {free} bytes free and needs {needed} \
             for the sealed copies it will mirror beside the plain ones"
        ),
        Ok(other) => format!("blob seal sweep: {other:?}"),
        Err(err) => format!("blob seal sweep failed: {err}"),
    };
    if last.as_deref() != Some(line.as_str()) {
        tracing::info!(at = store::now_ms(), "{line}");
        *last = Some(line);
    }
}
