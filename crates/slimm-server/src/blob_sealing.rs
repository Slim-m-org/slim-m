// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Turns sealing of new blobs on once the operator asked for it and the data key is recoverable.
//!
//! Sealing a blob ties it to the data key, so it waits until losing the data volume would not
//! also lose the key: the key is held outside the volume, or the operator exported it and typed
//! its checksum back. Until then blobs stay plain and the admin view says why. The answer can
//! change while the server runs, when the operator confirms the export, so it is re-read.
//!
//! [`media_for`] is the one way a process builds the media store it writes blobs through, the
//! server and every command-line tool alike, so none can write plain where the server would seal.

use std::time::Duration;

use crate::config::Config;
use crate::data_key::source;
use crate::media::second_files::SecondFiles;
use crate::media::{Media, Sealing};
use crate::store::{KeyOrigin, Store};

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

/// The media store for `config`, sealing as [`apply`] decides and recording every sealed placement.
pub async fn media_for(
    config: &Config,
    store: &Store,
) -> anyhow::Result<(Media, BlobSealingState)> {
    let sealing = Sealing::with_keys(store.blob_keys());
    let state = apply(store, &sealing, config.blob_sealing).await?;
    let root = std::path::Path::new(&config.attachments_dir);
    // Only what is sealed may leave this host.
    let second = crate::db::second_place::files().filter(|_| config.blob_sealing);
    let second = second.map(|files| SecondFiles::new(files, store.clone(), root));
    let sealing = sealing.with_second_files(second.clone());
    let media = Media::new(root, config.attachment_max_bytes)?
        .with_total_ceiling(config.max_total_attachment_bytes)
        .with_min_free_bytes(config.min_free_disk_bytes)
        .with_sealing(sealing)
        .with_ledger(store.blob_ledger().with_second_files(second));
    Ok((media, state))
}

/// The store and media a command-line tool writes blobs through: the key a running server would
/// load, admitted as the server admits it, and [`media_for`]. Never creates a key, and refuses
/// when blobs must be sealed and no key is there to seal them.
pub async fn open_for_tool(config: &Config) -> anyhow::Result<(Store, Media)> {
    let store = Store::new(crate::db::open(config).await?);
    let found = source::read_present(
        config.data_key.as_deref(),
        config.data_key_file.as_deref(),
        &config.database_path,
    )?;
    let store = match found {
        Some((key, from)) => {
            let store = store
                .with_data_key(key)
                .with_key_origin(KeyOrigin::of(config, from, None));
            crate::blob_rekey::finish(&store, &config.attachments_dir).await?;
            store.admit_data_key_for_tool().await?;
            store
        }
        None if config.blob_sealing || store.has_sealed_secrets().await? => anyhow::bail!(
            "blobs here are sealed or SLIMM_BLOB_SEALING asks for it, but there is no data key: \
             run this where the server runs, with its SLIMM_DATA_KEY or SLIMM_DATA_KEY_FILE"
        ),
        None => store,
    };
    let (media, state) = media_for(config, &store).await?;
    tracing::info!(state = state.as_str(), "blob sealing");
    Ok((store, media))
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
pub(crate) fn spawn_blob_sealing_gate(
    store: Store,
    sealing: Sealing,
    wanted: bool,
) -> tokio::task::JoinHandle<()> {
    crate::blocking::detached(async move {
        let mut last = None;
        let mut every = tokio::time::interval(RECHECK_EVERY);
        loop {
            every.tick().await;
            let _pass = crate::sleep::work::pass().await;
            match apply(&store, &sealing, wanted).await {
                Ok(state) if last != Some(state) => {
                    log_state(state);
                    last = Some(state);
                }
                Ok(_) => {}
                Err(err) => tracing::warn!(error = %err, "could not decide whether blobs seal"),
            }
            // Turned off stays off until a restart; only a wait for the key can end by itself.
            if !wanted && last.is_some() {
                return;
            }
        }
    })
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
