// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Turns sealing of new blobs on once the operator asked for it and the data key is recoverable.
//!
//! Sealing a blob ties it to the data key, so it waits until losing the data volume would not
//! also lose the key: the key is held outside the volume, or the operator exported it and typed
//! its checksum back. Until then blobs stay plain and the admin view says why. The answer can
//! change while the server runs, when the operator confirms the export, so it is re-read.

use std::time::Duration;

use crate::media::Sealing;
use crate::store::Store;

/// How often the recoverable check is re-read.
const RECHECK_EVERY: Duration = Duration::from_secs(60);

/// Why new blobs are or are not sealed right now.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BlobSealingState {
    /// `SLIMM_BLOB_SEALING` is off.
    Off,
    /// Asked for, but the data key is not recoverable yet.
    WaitingForRecoverableKey,
    On,
}

impl BlobSealingState {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Off => "off",
            Self::WaitingForRecoverableKey => "waiting_for_recoverable_key",
            Self::On => "on",
        }
    }
}

/// Decides and applies whether new blobs seal, returning the decision.
pub async fn apply(
    store: &Store,
    sealing: &Sealing,
    wanted: bool,
) -> anyhow::Result<BlobSealingState> {
    let state = if !wanted {
        BlobSealingState::Off
    } else if store.data_key_recoverable().await? {
        BlobSealingState::On
    } else {
        BlobSealingState::WaitingForRecoverableKey
    };
    sealing.set_wanted(wanted);
    sealing.set_enabled(state == BlobSealingState::On);
    Ok(state)
}

/// The state a handle is in now, without asking the store.
pub fn current(sealing: &Sealing) -> BlobSealingState {
    if !sealing.wanted() {
        BlobSealingState::Off
    } else if sealing.enabled() {
        BlobSealingState::On
    } else {
        BlobSealingState::WaitingForRecoverableKey
    }
}

/// The sentence the data key alert gains while sealing waits for the key to be recoverable.
pub const WAITING_NOTE: &str = "SLIMM_BLOB_SEALING is on, so attachments are sealed at rest as \
     soon as the key is safe; until then they stay plain.";

/// Applies the decision now and again every minute, logging each change.
pub(crate) fn spawn_blob_sealing_gate(store: Store, sealing: Sealing, wanted: bool) {
    tokio::spawn(async move {
        let mut last = None;
        let mut every = tokio::time::interval(RECHECK_EVERY);
        loop {
            every.tick().await;
            match apply(&store, &sealing, wanted).await {
                Ok(state) if last != Some(state) => {
                    log_state(state);
                    last = Some(state);
                }
                Ok(_) => {}
                Err(err) => tracing::warn!(error = %err, "could not decide whether blobs seal"),
            }
        }
    });
}

fn log_state(state: BlobSealingState) {
    match state {
        BlobSealingState::Off => tracing::info!("blob sealing is off"),
        BlobSealingState::On => tracing::info!("new blobs are sealed at rest"),
        BlobSealingState::WaitingForRecoverableKey => tracing::warn!(
            "SLIMM_BLOB_SEALING is on, but blobs stay plain until the data key is recoverable: \
             export it and confirm its checksum in the admin view, or load it from \
             SLIMM_DATA_KEY or SLIMM_DATA_KEY_FILE outside the data volume"
        ),
    }
}
