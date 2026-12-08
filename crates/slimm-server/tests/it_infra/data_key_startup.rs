// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The server refuses a data key that cannot open the sealed rows, whatever source it came from,
//! and never replaces a key file that holds anything. Run as the real binary, so the whole startup
//! order is under test; a held port turns any start that gets past the key into a bind error.

use std::net::TcpListener;
use std::path::Path;
use std::process::{Command, Output};

use sha2::{Digest, Sha256};
use slimm_server::data_key::DataKey;
use slimm_server::media::sealed_blob::BlobKeys;
use slimm_server::media::{Media, Sealing, to_hex};

use crate::identity_seed_sealing::{Rig, outside, rig};
use crate::support;

/// A database whose identity seed is still raw but whose attachments are sealed under its key.
async fn sealed_blobs_with_a_raw_seed() -> Rig {
    let rig = rig(outside()).await;
    assert!(!rig.store.has_sealed_identity_seed().await.unwrap());
    let sealing = Sealing::with_keys(BlobKeys::derive(&rig.key));
    sealing.set_enabled(true);
    let media = Media::new(rig.dir.join("media"), 1 << 20)
        .unwrap()
        .with_sealing(sealing)
        .with_ledger(rig.store.blob_ledger());
    let bytes = b"an attachment only the old key opens".to_vec();
    let (sha, size) = (Sha256::digest(&bytes), bytes.len() as i64);
    media.write_attachment(&to_hex(&sha), bytes).await.unwrap();
    rig.store
        .store_attachment(&sha, size, "text/plain", "a.txt", None)
        .await
        .unwrap();
    assert!(!rig.store.sealed_blobs().await.unwrap().is_empty());
    rig.pool.close().await;
    rig
}

fn start(dir: &Path, envs: &[(&str, &str)]) -> Output {
    let held = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = held.local_addr().unwrap().port().to_string();
    let mut command = Command::new(env!("CARGO_BIN_EXE_slimm-server"));
    command
        .env_clear()
        .env("SLIMM_BIND_ADDRESS", "127.0.0.1")
        .env("SLIMM_PORT", &port)
        .env("SLIMM_DATABASE_PATH", dir.join("slimm.db"))
        .env("SLIMM_ATTACHMENTS_DIR", dir.join("media"));
    for (name, value) in envs {
        command.env(name, value);
    }
    let output = command.output().expect("run the binary");
    drop(held);
    output
}

fn stderr(output: &Output) -> String {
    String::from_utf8_lossy(&output.stderr).into_owned()
}

fn key_file(dir: &Path, key: &DataKey) -> String {
    std::fs::create_dir_all(dir).unwrap();
    let path = dir.join("data.key");
    std::fs::write(&path, format!("{}\n", key.to_base64())).unwrap();
    path.to_string_lossy().into_owned()
}

/// C2: the seed is raw, so only the sealed blob rows can tell the key is wrong.
#[tokio::test]
async fn a_key_file_that_cannot_open_the_sealed_blobs_stops_the_start() {
    let rig = sealed_blobs_with_a_raw_seed().await;
    let (dir, right) = (&rig.dir, &rig.key);
    let (secrets, _secrets_guard) = support::TestDirGuard::new("slimm-startup-secrets");

    let wrong = key_file(&secrets.join("wrong"), &DataKey::ephemeral());
    let refused = start(dir, &[("SLIMM_DATA_KEY_FILE", &wrong)]);
    assert!(!refused.status.success());
    let text = stderr(&refused);
    assert!(text.contains("does not open"), "{text}");
    assert!(!text.contains("binding to"), "it got past the key: {text}");
    assert!(!dir.join("slimm-data.key").exists(), "no key was minted");

    let good = key_file(&secrets.join("right"), right);
    let started = start(dir, &[("SLIMM_DATA_KEY_FILE", &good)]);
    let text = stderr(&started);
    assert!(
        text.contains("binding to"),
        "the right key must start: {text}"
    );
}

/// C3: a file holding only a newline holds no key, and is never replaced while rows are sealed.
#[tokio::test]
async fn a_blank_volume_key_file_with_sealed_rows_stops_the_start_and_is_left_alone() {
    let rig = sealed_blobs_with_a_raw_seed().await;
    let dir = &rig.dir;
    for blank in ["\n", "  \n"] {
        std::fs::write(dir.join("slimm-data.key"), blank).unwrap();
        let refused = start(dir, &[]);
        assert!(!refused.status.success());
        let text = stderr(&refused);
        assert!(text.contains("restore the key"), "{text}");
        assert_eq!(
            std::fs::read_to_string(dir.join("slimm-data.key")).unwrap(),
            blank,
            "the file was replaced"
        );
    }
}

const PICTURE_USER: &str = "0190a000-0000-7000-8000-000000000001";

/// A database whose only sealed data is one profile picture, sealed under its key.
async fn sealed_picture_only() -> Rig {
    let rig = rig(outside()).await;
    let sealing = Sealing::with_keys(BlobKeys::derive(&rig.key));
    sealing.set_enabled(true);
    let media = Media::new(rig.dir.join("media"), 1 << 20)
        .unwrap()
        .with_sealing(sealing)
        .with_ledger(rig.store.blob_ledger());
    media
        .write_avatar(PICTURE_USER, b"a picture".to_vec())
        .await
        .unwrap();
    assert!(rig.store.has_sealed_pictures().await.unwrap());
    rig.pool.close().await;
    rig
}

/// A wrong key over a database whose only sealed data is a profile picture stops the start.
#[tokio::test]
async fn a_wrong_key_over_sealed_profile_pictures_stops_the_start() {
    let rig = sealed_picture_only().await;
    let (dir, right) = (&rig.dir, &rig.key);
    let (secrets, _secrets_guard) = support::TestDirGuard::new("slimm-startup-pictures");

    let wrong = key_file(&secrets.join("wrong"), &DataKey::ephemeral());
    let refused = start(dir, &[("SLIMM_DATA_KEY_FILE", &wrong)]);
    assert!(!refused.status.success());
    let text = stderr(&refused);
    assert!(text.contains("does not open"), "{text}");
    assert!(text.contains("profile pictures"), "{text}");
    assert!(!text.contains("binding to"), "it got past the key: {text}");

    let good = key_file(&secrets.join("right"), right);
    let started = start(dir, &[("SLIMM_DATA_KEY_FILE", &good)]);
    let text = stderr(&started);
    assert!(
        text.contains("binding to"),
        "the right key must start: {text}"
    );

    let allowed = start(
        dir,
        &[
            ("SLIMM_DATA_KEY_FILE", &wrong),
            ("SLIMM_DATA_KEY_ALLOW_NEW", "1"),
        ],
    );
    let text = stderr(&allowed);
    assert!(text.contains("binding to"), "ALLOW_NEW must start: {text}");
}

/// With no key file at all, sealed pictures count as sealed data, so no new key is minted.
#[tokio::test]
async fn a_missing_key_over_sealed_profile_pictures_is_not_replaced() {
    let rig = sealed_picture_only().await;
    let refused = start(&rig.dir, &[]);
    assert!(!refused.status.success());
    assert!(
        !rig.dir.join("slimm-data.key").exists(),
        "a new key was minted"
    );
}
