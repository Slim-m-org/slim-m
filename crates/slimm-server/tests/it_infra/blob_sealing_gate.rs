// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! New blobs seal only when the operator asked and the data key is recoverable, so an ignored
//! alert can never turn a restorable backup into an unrestorable one.

use slimm_server::blob_sealing::{BlobSealingState, apply};
use slimm_server::data_key::DataKey;
use slimm_server::data_key::source::KeySource;
use slimm_server::media::Sealing;
use slimm_server::store::{KeyOrigin, Store};

use crate::support;

fn origin(source: KeySource) -> KeyOrigin {
    KeyOrigin {
        source,
        stale_file: None,
        database_path: "/data/slimm.db".into(),
        keep_db_copies: false,
    }
}

async fn decide(store: &Store, wanted: bool) -> (BlobSealingState, bool) {
    let sealing = Sealing::with_keys(store.blob_keys());
    let state = apply(store, &sealing, wanted).await.unwrap();
    (state, sealing.enabled())
}

#[tokio::test]
async fn a_key_only_the_data_volume_holds_keeps_blobs_plain_until_it_is_exported() {
    let (store, _guard) = support::new_store("slimm-blob-sealing-volume").await;
    let store = store
        .with_data_key(DataKey::from_bytes([1u8; 32]))
        .with_key_origin(origin(KeySource::VolumeFile("/data/data.key".into())));
    assert_eq!(decide(&store, false).await, (BlobSealingState::Off, false));
    assert_eq!(
        decide(&store, true).await,
        (BlobSealingState::WaitingForRecoverableKey, false)
    );

    assert!(!store.data_key_status().await.unwrap().recoverable);
    let typed = DataKey::from_bytes([1u8; 32]).checksum();
    assert!(store.confirm_data_key_export(&typed).await.unwrap());
    assert_eq!(decide(&store, true).await, (BlobSealingState::On, true));
    assert_eq!(decide(&store, false).await, (BlobSealingState::Off, false));
}

#[tokio::test]
async fn a_key_held_outside_the_volume_seals_at_once() {
    let (store, _guard) = support::new_store("slimm-blob-sealing-env").await;
    let store = store.with_key_origin(origin(KeySource::Environment));
    assert_eq!(decide(&store, true).await, (BlobSealingState::On, true));
}
