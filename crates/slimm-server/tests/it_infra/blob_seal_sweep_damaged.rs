// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A plain copy the seal sweep finds is not the content its name says is set aside for the
//! operator, sealed under its keyed name, so no plaintext of it stays under the media root. The
//! orphan sweep keeps it and `slimm-server open-damaged` reads it back.

use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

use sha2::{Digest, Sha256};
use slimm_server::data_key::DataKey;
use slimm_server::media::sealed_blob::{self, BlobKeys};
use slimm_server::media::{Media, to_hex};
use slimm_server::store::{KeptOriginal, Store};

use crate::blob_seal_sweep::{media, names, settings, stored_plain, sweep_until_done};
use crate::data_key_cli::{run, text};
use crate::support;

/// The key `blob_seal_sweep::media` seals under.
fn key() -> DataKey {
    DataKey::from_bytes([3u8; 32])
}

fn opened(path: &Path) -> Vec<u8> {
    let sealed = std::fs::read(path).unwrap();
    sealed_blob::open(&BlobKeys::derive(&key()), &sealed).expect("sealed under the data key")
}

/// Every file under `dir`, at any depth.
fn files_under(dir: &Path) -> Vec<PathBuf> {
    let mut found = Vec::new();
    for entry in std::fs::read_dir(dir).unwrap() {
        let path = entry.unwrap().path();
        if path.is_dir() {
            found.extend(files_under(&path));
        } else {
            found.push(path);
        }
    }
    found
}

fn assert_no_plaintext(media: &Media, plain: &[u8]) {
    let root = media.volume_dir().parent().unwrap();
    for file in files_under(root) {
        let bytes = std::fs::read(&file).unwrap();
        assert!(
            !bytes.windows(plain.len()).any(|w| w == plain),
            "{} holds the plaintext",
            file.display()
        );
    }
}

/// Seals `hex`, then puts `wrong` where its plain copy would be and loses its sealed copy, and
/// sweeps; returns the name the wrong bytes were set aside under.
async fn set_aside(store: &Store, media: &Media, hex: &str, wrong: &[u8]) -> String {
    media.sealing().set_enabled(true);
    sweep_until_done(store, media, &settings(None)).await;
    let sealed = media.sealed_name(hex).unwrap();
    std::fs::remove_file(media.volume_dir().join(&sealed)).unwrap();
    std::fs::write(media.volume_dir().join(hex), wrong).unwrap();
    sweep_until_done(store, media, &settings(None)).await;
    format!("{sealed}.damaged")
}

#[tokio::test]
async fn a_plain_copy_that_does_not_match_its_hash_is_sealed_aside_not_served() {
    for wrong in [&b"something else"[..], b"stored twin"] {
        let (store, _guard) = support::new_store("slimm-seal-sweep-dup-mismatch").await;
        let media = media(&store);
        let hex = stored_plain(&store, &media, b"stored once").await;

        let aside = set_aside(&store, &media, &hex, wrong).await;

        let dir = media.volume_dir();
        assert_eq!(opened(&dir.join(&aside)), wrong, "kept for the operator");
        assert_no_plaintext(&media, wrong);
        assert!(
            !dir.join(&hex).exists(),
            "never served as the content it is not"
        );
        assert!(!dir.join(media.sealed_name(&hex).unwrap()).exists());
        assert!(media.read_attachment(&hex).await.is_err());
    }
}

#[tokio::test]
async fn a_plain_original_that_is_not_the_recorded_size_is_sealed_aside_not_sealed_as_it() {
    let (store, _guard) = support::new_store("slimm-seal-sweep-orig-size").await;
    let media = media(&store);
    let photo = b"a photo stored before sealing".to_vec();
    let sha = Sha256::digest(&photo).to_vec();
    let hex = to_hex(&sha);
    let wrong = b"a different, longer picture".to_vec();
    media.write_attachment(&hex, photo.clone()).await.unwrap();
    media.write_original(&hex, wrong.clone()).await.unwrap();
    let kept = KeptOriginal {
        size: 12,
        content_type: "image/jpeg".into(),
        filename: "o.jpg".into(),
    };
    store
        .store_attachment_with_original(
            &sha,
            photo.len() as i64,
            "image/jpeg",
            "p.jpg",
            None,
            &kept,
        )
        .await
        .unwrap();
    media.sealing().set_enabled(true);

    sweep_until_done(&store, &media, &settings(None)).await;

    let aside = format!("{}.orig.damaged", media.sealed_name(&hex).unwrap());
    let on_disk = names(media.volume_dir());
    assert!(on_disk.contains(&aside), "{on_disk:?}");
    assert!(!on_disk.contains(&format!("{hex}.orig")), "{on_disk:?}");
    assert_eq!(opened(&media.volume_dir().join(&aside)), wrong);
    assert_no_plaintext(&media, &wrong);
    assert_eq!(
        store.sealed_blobs().await.unwrap().len(),
        1,
        "only the photo"
    );
    assert!(media.open_original(&hex).await.is_err());
}

#[tokio::test]
async fn the_orphan_sweep_keeps_a_set_aside_copy_however_old() {
    let (store, _guard) = support::new_store("slimm-seal-sweep-aside-kept").await;
    let media = media(&store);
    let hex = stored_plain(&store, &media, b"stored once").await;
    let aside = set_aside(&store, &media, &hex, b"something else").await;

    let a_year_on = SystemTime::now() + Duration::from_secs(365 * 24 * 60 * 60);
    slimm_server::blobs::collect_garbage(&store, &media, a_year_on)
        .await
        .unwrap();

    assert!(
        media.volume_dir().join(&aside).exists(),
        "only the operator removes it"
    );
}

#[tokio::test]
async fn open_damaged_prints_a_set_aside_copy_under_the_servers_key_or_a_given_one() {
    let (store, _guard) = support::new_store("slimm-seal-sweep-aside-open").await;
    let media = media(&store);
    let hex = stored_plain(&store, &media, b"stored once").await;
    let aside = set_aside(&store, &media, &hex, b"something else").await;
    let path = media.volume_dir().join(&aside);
    let path = path.to_str().unwrap();
    let (dir, _dir_guard) = support::TestDirGuard::new("slimm-open-damaged");
    std::fs::create_dir_all(&dir).unwrap();
    let db = dir.join("slimm.db");
    let db = ("SLIMM_DATABASE_PATH", db.to_str().unwrap());

    let out = run(
        &["open-damaged", path],
        &[db, ("SLIMM_DATA_KEY", &key().to_base64())],
    );
    assert!(out.status.success(), "{}", text(&out.stderr));
    assert_eq!(out.stdout, b"something else");

    let key_file = dir.join("old.key");
    std::fs::write(&key_file, key().to_base64()).unwrap();
    let other = DataKey::ephemeral().to_base64();
    let args = [
        "open-damaged",
        path,
        "--key-file",
        key_file.to_str().unwrap(),
    ];
    let out = run(&args, &[db, ("SLIMM_DATA_KEY", &other)]);
    assert!(out.status.success(), "{}", text(&out.stderr));
    assert_eq!(out.stdout, b"something else", "the key that sealed it");

    let out = run(&["open-damaged", path], &[db, ("SLIMM_DATA_KEY", &other)]);
    assert!(!out.status.success(), "a wrong key prints nothing");
    assert!(out.stdout.is_empty());

    let content = media.volume_dir().join(media.sealed_name(&hex).unwrap());
    let out = run(
        &["open-damaged", content.to_str().unwrap()],
        &[db, ("SLIMM_DATA_KEY", &key().to_base64())],
    );
    assert!(
        !out.status.success(),
        "only a set-aside copy: {}",
        text(&out.stdout)
    );
}
