// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
use super::*;
use crate::media::to_hex;
use sha2::{Digest, Sha256};

use futures_util::stream;

pub(super) struct Dirs {
    pub(super) root: PathBuf,
    pub(super) uploads: Uploads,
}

impl Drop for Dirs {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.root);
    }
}

pub(super) fn dirs() -> Dirs {
    let root = std::env::temp_dir().join(format!("slimm-upload-session-test-{}", Uuid::now_v7()));
    let uploads_dir = root.join("uploads");
    let attachments_dir = root.join("attachments");
    std::fs::create_dir_all(&uploads_dir).unwrap();
    std::fs::create_dir_all(&attachments_dir).unwrap();
    Dirs {
        uploads: Uploads::new(uploads_dir, attachments_dir),
        root,
    }
}

pub(super) fn meta(size: u64) -> UploadMeta {
    UploadMeta {
        user_id: Uuid::now_v7().to_string(),
        filename: "big.iso".into(),
        size,
        created_at: crate::store::now_ms(),
        voice: None,
    }
}

pub(super) fn body(parts: &[&[u8]]) -> impl Stream<Item = Result<Vec<u8>, io::Error>> {
    stream::iter(parts.iter().map(|p| Ok(p.to_vec())).collect::<Vec<_>>())
}

#[tokio::test]
async fn parts_in_order_assemble_the_file_and_hash_it_whole() {
    let d = dirs();
    let id = d.uploads.create(meta(10)).await.unwrap();
    assert_eq!(d.uploads.append(id, 0, body(&[b"hello"])).await.unwrap(), 5);
    assert_eq!(
        d.uploads
            .append(id, 5, body(&[b"wor", b"ld"]))
            .await
            .unwrap(),
        10
    );

    let done = d
        .uploads
        .begin_completion(id)
        .await
        .unwrap()
        .finish()
        .await
        .unwrap()
        .expect("complete");
    assert_eq!(done.size, 10);
    assert_eq!(done.hex_id, to_hex(&Sha256::digest(b"helloworld")));
    assert_eq!(done.sniff_prefix, b"helloworld");

    d.uploads.place(id, &done.hex_id).await.unwrap();
    let stored = std::fs::read(d.root.join("attachments").join(&done.hex_id)).unwrap();
    assert_eq!(stored, b"helloworld");
    assert!(
        d.uploads.status(id).await.unwrap().is_none(),
        "the session is gone"
    );
}

#[tokio::test]
async fn a_retried_part_at_a_stale_offset_is_refused_with_the_real_one() {
    let d = dirs();
    let id = d.uploads.create(meta(10)).await.unwrap();
    d.uploads.append(id, 0, body(&[b"hello"])).await.unwrap();
    match d.uploads.append(id, 0, body(&[b"hello"])).await {
        Err(AppendError::OffsetMismatch(5)) => {}
        other => panic!("expected the real offset, got {other:?}"),
    }
    assert_eq!(d.uploads.status(id).await.unwrap().unwrap().1, 5);
}

#[tokio::test]
async fn a_part_past_the_declared_size_is_refused() {
    let d = dirs();
    let id = d.uploads.create(meta(4)).await.unwrap();
    assert!(matches!(
        d.uploads.append(id, 0, body(&[b"hello"])).await,
        Err(AppendError::TooLarge)
    ));
}

#[tokio::test]
async fn a_cut_stream_keeps_what_arrived_so_the_client_resumes_from_there() {
    let d = dirs();
    let id = d.uploads.create(meta(10)).await.unwrap();
    let cut = stream::iter(vec![
        Ok(b"hel".to_vec()),
        Err(io::Error::other("connection reset")),
    ]);
    assert!(matches!(
        d.uploads.append(id, 0, cut).await,
        Err(AppendError::Body)
    ));
    assert_eq!(d.uploads.status(id).await.unwrap().unwrap().1, 3);
    assert_eq!(
        d.uploads.append(id, 3, body(&[b"loworld"])).await.unwrap(),
        10
    );
}

#[tokio::test]
async fn an_incomplete_session_does_not_finish() {
    let d = dirs();
    let id = d.uploads.create(meta(10)).await.unwrap();
    d.uploads.append(id, 0, body(&[b"hello"])).await.unwrap();
    assert!(
        d.uploads
            .begin_completion(id)
            .await
            .unwrap()
            .finish()
            .await
            .unwrap()
            .is_none()
    );
}

#[tokio::test]
async fn a_session_being_completed_refuses_parts_and_a_second_completion_until_it_is_placed() {
    let d = dirs();
    let id = d.uploads.create(meta(5)).await.unwrap();
    d.uploads.append(id, 0, body(&[b"hello"])).await.unwrap();
    let completing = d.uploads.begin_completion(id).await.unwrap();
    let done = completing.finish().await.unwrap().expect("complete");

    assert!(matches!(
        d.uploads.begin_completion(id).await,
        Err(AppendError::Busy)
    ));
    assert!(matches!(
        d.uploads.append(id, 5, body(&[b"!"])).await,
        Err(AppendError::Busy)
    ));
    d.uploads.place(id, &done.hex_id).await.unwrap();
    assert!(d.uploads.is_busy(id), "placed, but not yet remembered");
    drop(completing);
    assert!(!d.uploads.is_busy(id));
}

#[tokio::test]
async fn a_session_being_written_refuses_a_second_writer() {
    let d = dirs();
    let id = d.uploads.create(meta(10)).await.unwrap();
    let held = d.uploads.claim(id).expect("first claim");
    assert!(matches!(
        d.uploads.append(id, 0, body(&[b"hello"])).await,
        Err(AppendError::Busy)
    ));
    drop(held);
    assert_eq!(d.uploads.append(id, 0, body(&[b"hello"])).await.unwrap(), 5);
}

#[tokio::test]
async fn the_sweep_drops_only_expired_sessions() {
    let d = dirs();
    let ttl = UPLOAD_SESSION_TTL.as_millis() as i64;
    let old = d
        .uploads
        .create(UploadMeta {
            created_at: 1_000,
            voice: None,
            ..meta(10)
        })
        .await
        .unwrap();
    let fresh = d
        .uploads
        .create(UploadMeta {
            created_at: 1_000 + ttl,
            voice: None,
            ..meta(10)
        })
        .await
        .unwrap();

    assert_eq!(d.uploads.sweep_expired(1_001 + ttl).await.unwrap(), 1);
    assert!(d.uploads.status(old).await.unwrap().is_none());
    assert!(d.uploads.status(fresh).await.unwrap().is_some());
}

#[tokio::test]
async fn open_sessions_are_counted_per_member() {
    let d = dirs();
    let mine = meta(10);
    d.uploads.create(mine.clone()).await.unwrap();
    d.uploads.create(mine.clone()).await.unwrap();
    d.uploads.create(meta(10)).await.unwrap();
    assert_eq!(
        d.uploads
            .open_sessions_for(mine.user_id.clone(), crate::store::now_ms())
            .await
            .unwrap(),
        2
    );
}

#[tokio::test]
async fn completion_uses_the_hash_carried_from_the_parts() {
    let d = dirs();
    let id = d.uploads.create(meta(10)).await.unwrap();
    d.uploads
        .append(id, 0, body(&[b"helloworld"]))
        .await
        .unwrap();
    let data = d.root.join("uploads").join(id.to_string()).join(DATA_FILE);
    std::fs::write(&data, b"XXXXXXXXXX").unwrap();

    let done = d
        .uploads
        .begin_completion(id)
        .await
        .unwrap()
        .finish()
        .await
        .unwrap()
        .expect("complete");
    assert_eq!(
        done.hex_id,
        to_hex(&Sha256::digest(b"helloworld")),
        "the bytes as they arrived, not a re-read",
    );
}

#[tokio::test]
async fn a_session_that_outlived_a_restart_is_re_read_from_disk() {
    let d = dirs();
    let id = d.uploads.create(meta(10)).await.unwrap();
    d.uploads.append(id, 0, body(&[b"hello"])).await.unwrap();

    let restarted = Uploads::new(d.root.join("uploads"), d.root.join("attachments"));
    assert_eq!(
        restarted.append(id, 5, body(&[b"world"])).await.unwrap(),
        10
    );
    let done = restarted
        .begin_completion(id)
        .await
        .unwrap()
        .finish()
        .await
        .unwrap()
        .expect("complete");
    assert_eq!(done.hex_id, to_hex(&Sha256::digest(b"helloworld")));
    assert_eq!(done.sniff_prefix, b"helloworld");
}

pub(super) async fn finished(d: &Dirs, content: &[u8]) -> (Uuid, FinishedUpload) {
    let id = d.uploads.create(meta(content.len() as u64)).await.unwrap();
    d.uploads.append(id, 0, body(&[content])).await.unwrap();
    let done = d
        .uploads
        .begin_completion(id)
        .await
        .unwrap()
        .finish()
        .await
        .unwrap()
        .expect("complete");
    (id, done)
}

#[tokio::test]
async fn placing_replaces_a_torn_copy_stored_at_the_content_name() {
    let d = dirs();
    let (id, done) = finished(&d, b"helloworld").await;
    let stored = d.root.join("attachments").join(&done.hex_id);
    std::fs::write(&stored, b"hel").unwrap();

    d.uploads.place(id, &done.hex_id).await.unwrap();

    assert_eq!(std::fs::read(&stored).unwrap(), b"helloworld");
}

#[tokio::test]
async fn placing_at_a_shared_name_keeps_the_file_already_stored() {
    let d = dirs();
    let (id, _) = finished(&d, b"helloworld").await;
    let shared = "ef".repeat(32);
    let kept = d.root.join("attachments").join(format!("{shared}.orig"));
    std::fs::write(&kept, b"first original").unwrap();

    let prepared = d.uploads.prepare_as_original_of(id, &shared).await.unwrap();
    d.uploads.place_prepared(prepared).await.unwrap();

    assert_eq!(std::fs::read(&kept).unwrap(), b"first original");
    assert!(d.uploads.status(id).await.unwrap().is_none());
}

pub(super) fn sealing_off_but_keyed(d: &mut Dirs) -> Sealing {
    let keys = BlobKeys::derive(&crate::data_key::DataKey::from_bytes([5u8; 32]));
    let sealing = Sealing::with_keys(keys);
    d.uploads.use_sealing(sealing.clone());
    sealing
}

pub(super) fn on_disk(dir: &std::path::Path) -> Vec<String> {
    std::fs::read_dir(dir)
        .unwrap()
        .map(|e| e.unwrap().file_name().into_string().unwrap())
        .collect()
}

#[tokio::test]
async fn a_session_opened_before_sealing_never_places_a_plain_blob() {
    let mut d = dirs();
    let sealing = sealing_off_but_keyed(&mut d);
    let id = d.uploads.create(meta(10)).await.unwrap();
    d.uploads.append(id, 0, body(&[b"hello"])).await.unwrap();
    sealing.set_enabled(true);
    d.uploads.append(id, 5, body(&[b"world"])).await.unwrap();
    assert!(
        !d.root
            .join("uploads")
            .join(id.to_string())
            .join("data")
            .exists(),
        "no plaintext stays in the session"
    );

    let done = d
        .uploads
        .begin_completion(id)
        .await
        .unwrap()
        .finish()
        .await
        .unwrap()
        .expect("complete");
    assert_eq!(done.hex_id, to_hex(&Sha256::digest(b"helloworld")));
    d.uploads.place(id, &done.hex_id).await.unwrap();
    let placed = on_disk(&d.root.join("attachments"));
    assert!(!placed.contains(&done.hex_id), "{placed:?}");
    assert_eq!(placed.len(), 1);
}

#[tokio::test]
async fn a_plain_session_finished_after_sealing_turned_on_places_sealed() {
    let mut d = dirs();
    let sealing = sealing_off_but_keyed(&mut d);
    let (id, done) = finished(&d, b"helloworld").await;
    sealing.set_enabled(true);
    d.uploads.place(id, &done.hex_id).await.unwrap();
    assert!(!on_disk(&d.root.join("attachments")).contains(&done.hex_id));
}

#[tokio::test]
async fn the_sweep_seals_an_idle_plain_session_and_it_resumes() {
    let mut d = dirs();
    let sealing = sealing_off_but_keyed(&mut d);
    let id = d.uploads.create(meta(10)).await.unwrap();
    d.uploads.append(id, 0, body(&[b"hello"])).await.unwrap();
    sealing.set_enabled(true);
    let idle = crate::store::now_ms() + UPLOAD_SESSION_IDLE.as_millis() as i64 + 1_000;
    d.uploads.sweep_expired(idle).await.unwrap();
    let dir = d.root.join("uploads").join(id.to_string());
    assert!(!dir.join("data").exists());
    assert_eq!(d.uploads.status(id).await.unwrap().unwrap().1, 5);
    assert_eq!(
        d.uploads.append(id, 5, body(&[b"world"])).await.unwrap(),
        10
    );
}

#[tokio::test]
async fn a_part_for_an_expired_session_is_refused_before_the_sweep_runs() {
    let d = dirs();
    let ttl = UPLOAD_SESSION_TTL.as_millis() as i64;
    let stale = UploadMeta {
        created_at: crate::store::now_ms() - ttl - 1_000,
        voice: None,
        ..meta(10)
    };
    let id = d.uploads.create(stale).await.unwrap();
    assert!(matches!(
        d.uploads.append(id, 0, body(&[b"hello"])).await,
        Err(AppendError::Missing)
    ));
}

#[tokio::test]
async fn a_stray_file_in_the_sessions_directory_does_not_stop_the_sweep() {
    let d = dirs();
    let stale = UploadMeta {
        created_at: 1_000,
        voice: None,
        ..meta(10)
    };
    for _ in 0..6 {
        d.uploads.create(stale.clone()).await.unwrap();
    }
    std::fs::write(d.root.join("uploads").join("stray.txt"), b"x").unwrap();
    let removed = d
        .uploads
        .sweep_expired(crate::store::now_ms())
        .await
        .unwrap();
    assert_eq!(removed, 7);
    assert!(on_disk(&d.root.join("uploads")).is_empty());
}

fn age(d: &Dirs, id: Uuid, by: std::time::Duration) {
    std::fs::File::options()
        .write(true)
        .open(d.uploads.activity_file(id))
        .unwrap()
        .set_modified(std::time::SystemTime::now() - by)
        .unwrap();
}

#[tokio::test]
async fn opening_an_id_again_finds_the_session_it_holds() {
    let d = dirs();
    let id = Uuid::now_v7();
    let mine = meta(10);
    assert!(matches!(
        d.uploads.open(id, mine.clone()).await.unwrap(),
        Opened::Created
    ));
    d.uploads.append(id, 0, body(&[b"hel"])).await.unwrap();

    match d.uploads.open(id, meta(10)).await.unwrap() {
        Opened::Existing(found, 3) => assert_eq!(found, mine, "the first open's metadata"),
        other => panic!("expected the open session, got {other:?}"),
    }
}

#[tokio::test]
async fn the_sweep_drops_an_empty_session_left_idle_and_keeps_one_with_bytes() {
    let d = dirs();
    let idle = UPLOAD_SESSION_IDLE + std::time::Duration::from_secs(60);
    let empty = d.uploads.create(meta(10)).await.unwrap();
    let started = d.uploads.create(meta(10)).await.unwrap();
    d.uploads.append(started, 0, body(&[b"hel"])).await.unwrap();
    let fresh = d.uploads.create(meta(10)).await.unwrap();
    age(&d, empty, idle);
    age(&d, started, idle);

    assert_eq!(
        d.uploads
            .sweep_expired(crate::store::now_ms())
            .await
            .unwrap(),
        1
    );
    assert!(d.uploads.status(empty).await.unwrap().is_none());
    assert!(
        d.uploads.status(started).await.unwrap().is_some(),
        "it can resume"
    );
    assert!(d.uploads.status(fresh).await.unwrap().is_some());
}

#[tokio::test]
async fn startup_seals_a_plain_session_that_is_not_idle() {
    let mut d = dirs();
    let sealing = sealing_off_but_keyed(&mut d);
    let id = d.uploads.create(meta(10)).await.unwrap();
    d.uploads.append(id, 0, body(&[b"hello"])).await.unwrap();
    sealing.set_enabled(true);
    let dir = d.root.join("uploads").join(id.to_string());

    d.uploads.seal_plain_sessions_at_startup().await;

    assert!(
        !dir.join("data").exists(),
        "no plaintext survives a restart"
    );
    assert_eq!(d.uploads.status(id).await.unwrap().unwrap().1, 5);
}

#[tokio::test]
async fn startup_removes_the_plain_copy_a_crash_left_beside_a_sealed_one() {
    let mut d = dirs();
    let sealing = sealing_off_but_keyed(&mut d);
    let id = d.uploads.create(meta(10)).await.unwrap();
    d.uploads.append(id, 0, body(&[b"hello"])).await.unwrap();
    let dir = d.root.join("uploads").join(id.to_string());
    let plain = std::fs::read(dir.join("data")).unwrap();
    sealing.set_enabled(true);
    d.uploads.seal_plain_sessions_at_startup().await;
    std::fs::write(dir.join("data"), plain).unwrap();

    d.uploads
        .sweep_expired(crate::store::now_ms())
        .await
        .unwrap();

    assert!(
        !dir.join("data").exists(),
        "a leftover needs no idle wait to go"
    );
    assert_eq!(d.uploads.status(id).await.unwrap().unwrap().1, 5);
}

#[tokio::test]
async fn a_failed_migration_leaves_no_sealed_scratch_behind() {
    let mut d = dirs();
    let sealing = sealing_off_but_keyed(&mut d);
    let id = d.uploads.create(meta(10)).await.unwrap();
    let dir = d.root.join("uploads").join(id.to_string());
    std::fs::remove_file(dir.join("data")).unwrap();
    std::fs::create_dir(dir.join("data")).unwrap();
    sealing.set_enabled(true);

    d.uploads.seal_plain_sessions_at_startup().await;

    assert!(!dir.join("migrating").exists(), "the scratch is cleaned up");
    assert!(dir.join("data").is_dir(), "the plain session is untouched");
}
