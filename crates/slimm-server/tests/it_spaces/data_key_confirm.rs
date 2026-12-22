// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `GET /space/data-key` and `POST /space/data-key/confirm`: the admin confirms a key export by
//! typing its checksum back; the key itself never crosses the API.

use std::path::PathBuf;
use std::time::{Duration, Instant};

use axum::http::StatusCode;
use serde_json::json;
use slimm_server::data_key::DataKey;
use slimm_server::data_key::source::KeySource;
use slimm_server::store::KeyOrigin;
use tower::ServiceExt;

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

/// Sealing shortens one pooled connection's busy timeout for a moment. An admin who closes the page
/// in that moment must not leave that connection giving up early on every later write.
#[tokio::test]
async fn a_confirm_dropped_while_it_seals_leaves_every_connection_its_busy_timeout() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-data-key-dropped").await;
    let key = DataKey::ephemeral();
    let store = store.with_data_key(key.clone()).with_key_origin(KeyOrigin {
        source: KeySource::VolumeFile(PathBuf::from("/data/slimm-data.key")),
        stale_file: None,
        database_path: PathBuf::from("/nonexistent/slimm.db"),
        keep_db_copies: false,
    });
    store.server_identity().await.unwrap();
    let admin = support::app::register_account(&store, "root").await;
    let router = support::app::app(store);
    let normal = busy_timeouts(&pool).await[0];
    let mut reader = pool.begin().await.unwrap();
    sqlx::query("SELECT COUNT(*) FROM users")
        .execute(&mut *reader)
        .await
        .unwrap();

    let confirm = router.oneshot(support::app::request(
        "POST",
        "/space/data-key/confirm",
        Some(&admin.token),
        Some(json!({ "checksum": key.checksum() })),
    ));
    let sealed_at = std::cell::Cell::new(None);
    support::dropped::drop_after_commit(confirm, || {
        let pool = pool.clone();
        let sealed_at = &sealed_at;
        async move {
            let sealed: i64 = sqlx::query_scalar(
                "SELECT COUNT(*) FROM server_identity WHERE secret_key_sealed IS NOT NULL",
            )
            .fetch_one(&pool)
            .await
            .unwrap();
            if sealed > 0 && sealed_at.get().is_none() {
                sealed_at.set(Some(Instant::now()));
            }
            // Long enough to be inside the checkpoint that waits on the reader, short of its end.
            sealed_at
                .get()
                .is_some_and(|at| at.elapsed() > Duration::from_millis(300))
        }
    })
    .await;

    // The checkpoint gives up on the reader within about two seconds, and then the timeout is back.
    tokio::time::sleep(Duration::from_secs(3)).await;
    drop(reader);
    let after = busy_timeouts(&pool).await;
    assert!(after.iter().all(|ms| *ms == normal), "{after:?}");
}

/// The busy timeout of every connection in the pool.
async fn busy_timeouts(pool: &sqlx::SqlitePool) -> Vec<i64> {
    let mut held = Vec::new();
    let mut found = Vec::new();
    for _ in 0..pool.size() {
        let mut conn = pool.acquire().await.unwrap();
        found.push(
            sqlx::query_scalar("PRAGMA busy_timeout")
                .fetch_one(&mut *conn)
                .await
                .unwrap(),
        );
        held.push(conn);
    }
    found
}
