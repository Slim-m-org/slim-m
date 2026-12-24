// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What an admin hears about the backup beyond pass and fail: sealing held back for room on the
//! backup disk, a picture the server cannot record for the backup, and the backup's own notes
//! beside a failed drill.

use std::time::Duration;

use axum::http::StatusCode;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use slimm_server::admin_alerts::{Monitor, MonitorSettings};
use slimm_server::data_key::DataKey;
use slimm_server::http::{self, AppState, BackupStatusDir};
use slimm_server::media::sealed_blob::BlobKeys;
use slimm_server::media::{Media, Sealing, to_hex};
use slimm_server::run_attachment_sweep_pass;
use slimm_server::store::Store;

use crate::support;
use support::app::call;

const USER: &str = "0190a000-0000-7000-8000-000000000001";
const HOUR_MS: i64 = 3_600_000;

fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64
}

fn sealed_media() -> Media {
    let sealing = Sealing::with_keys(BlobKeys::derive(&DataKey::from_bytes([6u8; 32])));
    sealing.set_enabled(true);
    Media::for_tests().with_sealing(sealing)
}

struct Deployment {
    store: Store,
    state: AppState,
    router: axum::Router,
    admin: String,
    status: std::path::PathBuf,
    _guards: (support::TestDbGuard, support::TestDirGuard),
}

impl Deployment {
    async fn new(prefix: &str, media: Media) -> Self {
        let (store, db_guard) = support::new_store(prefix).await;
        let admin = support::app::register_account(&store, "root").await.token;
        let media = media.with_ledger(store.blob_ledger());
        let state = support::app::builder(store.clone()).media(media).build();
        let (status, dir_guard) = support::TestDirGuard::new(&format!("{prefix}-status"));
        std::fs::create_dir_all(&status).unwrap();
        let router = http::router(state.clone()).layer(axum::Extension(BackupStatusDir(Some(
            status.to_string_lossy().into_owned(),
        ))));
        Self {
            store,
            state,
            router,
            admin,
            status,
            _guards: (db_guard, dir_guard),
        }
    }

    fn report(&self, body: Value) {
        std::fs::write(self.status.join("status.json"), body.to_string()).unwrap();
    }

    fn monitor(&self) -> Monitor {
        Monitor::new(
            &self.state,
            MonitorSettings {
                data_dir: std::env::temp_dir(),
                backup_status_dir: Some(self.status.to_string_lossy().into_owned()),
                min_disk_free_mb: 0,
                managed: false,
            },
        )
    }

    async fn tick(&self) {
        self.monitor().tick(now_ms(), Duration::from_secs(60)).await;
    }

    async fn get(&self, path: &str) -> Value {
        let (status, body) = call(&self.router, "GET", path, Some(&self.admin), None).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body
    }

    /// The detail of each open alert, by `kind:subject`.
    async fn open(&self) -> Vec<(String, String)> {
        let body = self.get("/space/alerts").await;
        body["alerts"]
            .as_array()
            .unwrap()
            .iter()
            .filter(|alert| alert["resolved_at"].is_null())
            .map(|alert| {
                let kind = format!(
                    "{}:{}",
                    alert["kind"].as_str().unwrap(),
                    alert["subject"].as_str().unwrap()
                );
                (kind, alert["detail"].as_str().unwrap().to_owned())
            })
            .collect()
    }

    async fn open_kinds(&self) -> Vec<String> {
        self.open()
            .await
            .into_iter()
            .map(|(kind, _)| kind)
            .collect()
    }

    async fn plain_attachment(&self, bytes: &[u8]) {
        let sha = Sha256::digest(bytes).to_vec();
        let media = self.state.media.clone();
        media.sealing().set_enabled(false);
        media
            .write_attachment(&to_hex(&sha), bytes.to_vec())
            .await
            .unwrap();
        media.sealing().set_enabled(true);
        self.store
            .store_attachment(
                &sha,
                bytes.len() as i64,
                "application/octet-stream",
                "f.bin",
                None,
            )
            .await
            .unwrap();
    }
}

fn fresh(free: i64) -> Value {
    let now = now_ms();
    json!({ "ok": true, "finished_at_ms": now, "last_verified_at_ms": now, "target_free_bytes": free })
}

#[tokio::test]
async fn sealing_held_back_for_backup_room_is_an_alert_until_there_is_room() {
    let live = Deployment::new("slimm-backup-alert-room", sealed_media()).await;
    live.plain_attachment(&[1u8; 1000]).await;

    live.report(fresh(500));
    live.tick().await;
    let open = live.open().await;
    assert_eq!(
        open.iter().map(|(k, _)| k.as_str()).collect::<Vec<_>>(),
        ["backup:sealing_paused"]
    );
    assert!(open[0].1.contains("unencrypted"), "{}", open[0].1);

    live.report(fresh(5000));
    live.tick().await;
    assert!(live.open_kinds().await.is_empty());
}

#[tokio::test]
async fn a_backup_report_too_old_to_trust_holds_nothing_back() {
    let live = Deployment::new("slimm-backup-alert-stale", sealed_media()).await;
    live.plain_attachment(&[1u8; 1000]).await;
    let then = now_ms() - 72 * HOUR_MS;
    live.report(json!({ "ok": true, "finished_at_ms": then, "last_verified_at_ms": then, "target_free_bytes": 10 }));

    live.tick().await;

    assert_eq!(
        live.open_kinds().await,
        ["backup:"],
        "only the stale backup itself"
    );
}

#[tokio::test]
async fn a_failed_drill_alert_carries_what_the_backup_noted() {
    let live = Deployment::new("slimm-backup-alert-warning", Media::for_tests()).await;
    let now = now_ms();
    live.report(json!({
        "ok": false,
        "error": "drill: MISSING avatars/x.sealed",
        "warnings": ["1 file(s) changed while the backup ran"],
        "finished_at_ms": now,
        "last_verified_at_ms": now - HOUR_MS,
    }));

    live.tick().await;

    let open = live.open().await;
    assert_eq!(open.len(), 1, "{open:?}");
    assert!(
        open[0].1.contains("MISSING avatars/x.sealed"),
        "{}",
        open[0].1
    );
    assert!(
        open[0].1.contains("changed while the backup ran"),
        "{}",
        open[0].1
    );
}

#[tokio::test]
async fn an_open_backup_alert_follows_the_problem_when_it_changes() {
    let live = Deployment::new("slimm-backup-alert-changes", Media::for_tests()).await;
    let now = now_ms();
    let failed = |error: &str| json!({ "ok": false, "error": error, "finished_at_ms": now, "last_verified_at_ms": now - HOUR_MS });
    let mut monitor = live.monitor();
    live.report(failed("drill: MISSING avatars/x.sealed"));
    monitor.tick(now, Duration::from_secs(60)).await;
    live.report(failed("disk full"));
    monitor.tick(now, Duration::from_secs(60)).await;

    let open = live.open().await;
    assert_eq!(open.len(), 1, "{open:?}");
    assert!(open[0].1.contains("disk full"), "{}", open[0].1);
}

#[tokio::test]
async fn storage_shows_the_backup_notes_and_the_sealing_pause() {
    let live = Deployment::new("slimm-backup-alert-storage", sealed_media()).await;
    live.plain_attachment(&[1u8; 1000]).await;
    let mut report = fresh(500);
    report["warnings"] =
        json!(["the live deployment has orphaned database rows with no file behind them (1)"]);
    live.report(report);

    let backup = live.get("/space/storage").await["backup"].clone();

    assert_eq!(
        backup["warnings"][0],
        "the live deployment has orphaned database rows with no file behind them (1)"
    );
    assert_eq!(
        backup["sealing_paused"],
        json!({ "free_bytes": 500, "needed_bytes": 1000 })
    );

    live.report(fresh(5000));
    let backup = live.get("/space/storage").await["backup"].clone();
    assert!(backup["sealing_paused"].is_null(), "{backup}");
}

#[tokio::test]
async fn a_picture_the_server_cannot_record_for_the_backup_is_an_alert_until_it_is_replaced() {
    let unrecorded = sealed_media();
    unrecorded
        .write_avatar(USER, b"face".to_vec())
        .await
        .unwrap();
    let file = unrecorded
        .volume_dir()
        .parent()
        .unwrap()
        .join("avatars")
        .join(format!("{USER}.sealed"));
    let mut damaged = std::fs::read(&file).unwrap();
    damaged[50] ^= 1;
    std::fs::write(&file, damaged).unwrap();
    let live = Deployment::new("slimm-backup-alert-picture", unrecorded).await;

    run_attachment_sweep_pass(&live.store, &live.state.media).await;
    live.tick().await;
    let open = live.open().await;
    assert_eq!(
        open.iter().map(|(k, _)| k.as_str()).collect::<Vec<_>>(),
        ["backup:profile_pictures"]
    );
    assert!(open[0].1.contains(USER), "{}", open[0].1);

    live.state
        .media
        .write_avatar(USER, b"a new face".to_vec())
        .await
        .unwrap();
    run_attachment_sweep_pass(&live.store, &live.state.media).await;
    live.tick().await;
    assert!(live.open_kinds().await.is_empty());
}
