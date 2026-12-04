// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `GET /space/data-key` and `POST /space/data-key/confirm`: the admin confirms a key export by
//! typing its checksum back; the key itself never crosses the API.

use std::path::PathBuf;

use axum::http::StatusCode;
use serde_json::json;
use slimm_server::data_key::DataKey;
use slimm_server::data_key::source::KeySource;
use slimm_server::store::KeyOrigin;

use crate::support;
use support::app::call;

#[tokio::test]
async fn confirming_with_the_checksum_makes_the_key_recoverable_and_seals_the_identity() {
    let (store, _guard) = support::new_store("slimm-data-key-confirm").await;
    let key = DataKey::ephemeral();
    let store = store.with_data_key(key.clone()).with_key_origin(KeyOrigin {
        source: KeySource::VolumeFile(PathBuf::from("/data/slimm-data.key")),
        stale_file: None,
        database_path: PathBuf::from("/nonexistent/slimm.db"),
        keep_db_copies: false,
    });
    store.server_identity().await.unwrap();
    let admin = support::app::register_account(&store, "root").await;
    let member = support::app::register_account(&store, "nia").await;
    let router = support::app::app(store);

    let (denied, _) = call(&router, "GET", "/space/data-key", Some(&member.token), None).await;
    assert_eq!(denied, StatusCode::FORBIDDEN);

    let (status, body) = call(&router, "GET", "/space/data-key", Some(&admin.token), None).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["source"], "volume");
    assert_eq!(body["recoverable"], false);
    assert_eq!(body["identity_sealed"], false);
    assert!(!body.to_string().contains(&key.to_base64()));

    let (wrong, _) = call(
        &router,
        "POST",
        "/space/data-key/confirm",
        Some(&admin.token),
        Some(json!({ "checksum": "0000-0000" })),
    )
    .await;
    assert_eq!(wrong, StatusCode::BAD_REQUEST);

    let (ok, body) = call(
        &router,
        "POST",
        "/space/data-key/confirm",
        Some(&admin.token),
        Some(json!({ "checksum": key.checksum().to_uppercase() })),
    )
    .await;
    assert_eq!(ok, StatusCode::OK, "{body}");
    assert_eq!(body["recoverable"], true);
    assert_eq!(body["confirmed"], true);
    assert_eq!(body["identity_sealed"], true);
}

/// With SLIMM_BLOB_SEALING on and the key only in the volume, the status says blobs wait for a
/// recoverable key, and confirming the export turns sealing on at once.
#[tokio::test]
async fn confirming_the_export_turns_on_the_blob_sealing_that_waited_for_it() {
    let (store, _guard) = support::new_store("slimm-data-key-blob-sealing").await;
    let key = DataKey::ephemeral();
    let store = store.with_data_key(key.clone()).with_key_origin(KeyOrigin {
        source: KeySource::VolumeFile(PathBuf::from("/data/slimm-data.key")),
        stale_file: None,
        database_path: PathBuf::from("/nonexistent/slimm.db"),
        keep_db_copies: false,
    });
    let admin = support::app::register_account(&store, "root").await;
    let sealing = slimm_server::media::Sealing::with_keys(store.blob_keys());
    slimm_server::blob_sealing::apply(&store, &sealing, true)
        .await
        .unwrap();
    let media = slimm_server::media::Media::for_tests().with_sealing(sealing.clone());
    let router = support::app::builder(store).media(media).router();

    let (_, body) = call(&router, "GET", "/space/data-key", Some(&admin.token), None).await;
    assert_eq!(body["blob_sealing"], "waiting_for_recoverable_key");
    assert!(!sealing.enabled());

    let (ok, body) = call(
        &router,
        "POST",
        "/space/data-key/confirm",
        Some(&admin.token),
        Some(json!({ "checksum": key.checksum() })),
    )
    .await;
    assert_eq!(ok, StatusCode::OK, "{body}");
    assert_eq!(body["blob_sealing"], "on");
    assert!(sealing.enabled());
}
