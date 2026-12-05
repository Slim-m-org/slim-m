// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `check-data-key` judges a key as the server's start does: a key SLIMM_DATA_KEY_ALLOW_NEW let an
//! earlier start run on passes and names what it cannot open (E1, E16), and when a database's
//! only sealed data are profile pictures, opening one is what tells a wrong key (E2).

use std::path::{Path, PathBuf};
use std::process::Output;

use serde_json::json;
use slimm_server::data_key::DataKey;
use slimm_server::media::sealed_blob::BlobKeys;
use slimm_server::media::{Media, Sealing};
use slimm_server::store::{ModuleSettingDef, Store};

use crate::data_key_cli::{run, text};
use crate::identity_seed_sealing::{Rig, db_path, outside, rig};

const USER: &str = "0190a000-0000-7000-8000-000000000001";

fn check(rig: &Rig, key: &DataKey, media: Option<&Path>) -> Output {
    let key_file = rig.dir.join(format!("{}.key", key.checksum()));
    std::fs::write(&key_file, key.to_base64()).unwrap();
    let db = db_path(&rig.dir);
    let mut args = vec![
        "check-data-key".to_owned(),
        "--db".to_owned(),
        db.to_string_lossy().into_owned(),
        "--key-file".to_owned(),
        key_file.to_string_lossy().into_owned(),
    ];
    if let Some(media) = media {
        args.extend([
            "--media-dir".to_owned(),
            media.to_string_lossy().into_owned(),
        ]);
    }
    run(&args.iter().map(String::as_str).collect::<Vec<_>>(), &[])
}

async fn seal_a_module_secret(rig: &Rig) {
    sqlx::query(
        "INSERT INTO installed_modules (id, name, version, artifact_sha256, installed_at)
         VALUES ('fetcher', 'Fetcher', '1.0.0', '', 0)",
    )
    .execute(&rig.pool)
    .await
    .unwrap();
    let setting: ModuleSettingDef =
        serde_json::from_value(json!({ "key": "api_key", "type": "secret", "label": "API key" }))
            .unwrap();
    rig.store
        .apply_module_settings(
            "fetcher",
            &[setting],
            &[("api_key".to_owned(), Some(json!("hunter2")))],
        )
        .await
        .unwrap();
}

async fn seal_a_factor(rig: &Rig) {
    let ada = rig.store.create_user("ada", "Ada").await.unwrap();
    rig.store
        .begin_totp_enrolment(ada.id, "slim-m", "ada")
        .await
        .unwrap();
}

/// The database after the server started once on `second` with SLIMM_DATA_KEY_ALLOW_NEW=1.
async fn allowed_over(rig: &Rig, second: &DataKey) {
    let store: Store = rig.store.clone().with_data_key(second.clone());
    store.admit_data_key(true).await.unwrap();
    store
        .admit_data_key(false)
        .await
        .expect("the server starts on it again");
}

async fn assert_an_allowed_key_passes_naming(rig: Rig, unopened: &str) {
    let second = DataKey::ephemeral();
    allowed_over(&rig, &second).await;
    rig.pool.close().await;

    let ok = check(&rig, &second, None);
    let said = text(&ok.stdout);
    assert!(ok.status.success(), "{}", text(&ok.stderr));
    assert!(said.contains("SLIMM_DATA_KEY_ALLOW_NEW"), "{said}");
    assert!(said.contains(unopened), "{said}");

    let stranger = check(&rig, &DataKey::ephemeral(), None);
    let refused = text(&stranger.stderr);
    assert!(!stranger.status.success(), "{}", text(&stranger.stdout));
    assert!(
        refused.contains("does not open the sealed rows"),
        "{refused}"
    );
    assert!(refused.contains(unopened), "{refused}");
}

#[tokio::test]
async fn a_key_allowed_over_a_module_secret_passes_and_names_it() {
    let rig = rig(outside()).await;
    seal_a_module_secret(&rig).await;
    assert_an_allowed_key_passes_naming(rig, "module secrets").await;
}

#[tokio::test]
async fn a_key_allowed_over_a_two_factor_secret_passes_and_names_it() {
    let rig = rig(outside()).await;
    seal_a_factor(&rig).await;
    assert_an_allowed_key_passes_naming(rig, "two-factor secrets").await;
}

/// Media whose pictures `key` seals, recorded in `rig`'s ledger.
fn sealed_media(rig: &Rig, key: &DataKey) -> (Media, PathBuf) {
    let root = rig.dir.join("media");
    let sealing = Sealing::with_keys(BlobKeys::derive(key));
    sealing.set_enabled(true);
    let media = Media::new(&root, 10 << 20)
        .unwrap()
        .with_sealing(sealing)
        .with_ledger(rig.store.blob_ledger());
    (media, root)
}

#[tokio::test]
async fn sealed_pictures_tell_a_wrong_key_when_nothing_else_is_sealed() {
    let rig = rig(outside()).await;
    let (media, root) = sealed_media(&rig, &rig.key);
    media
        .write_avatar(USER, b"a picture".to_vec())
        .await
        .unwrap();
    rig.pool.close().await;

    let wrong = check(&rig, &DataKey::ephemeral(), Some(&root));
    let refused = text(&wrong.stderr);
    assert!(!wrong.status.success(), "{}", text(&wrong.stdout));
    assert!(
        refused.contains("does not open the sealed rows"),
        "{refused}"
    );
    assert!(refused.contains("profile pictures"), "{refused}");

    let right = check(&rig, &rig.key, Some(&root));
    assert!(right.status.success(), "{}", text(&right.stderr));
    assert!(
        text(&right.stdout).contains("opens"),
        "{}",
        text(&right.stdout)
    );

    let blind = check(&rig, &DataKey::ephemeral(), None);
    let said = text(&blind.stderr);
    assert!(!blind.status.success(), "{}", text(&blind.stdout));
    assert!(!said.contains("does not open"), "{said}");
    assert!(said.contains("--media-dir"), "{said}");
}

#[tokio::test]
async fn pictures_another_key_sealed_are_named_but_pass_a_key_the_identity_proves() {
    let rig = rig(outside()).await;
    rig.store.seal_identity_seed_if_recoverable().await.unwrap();
    let (media, root) = sealed_media(&rig, &DataKey::ephemeral());
    media
        .write_avatar(USER, b"a picture".to_vec())
        .await
        .unwrap();
    rig.pool.close().await;

    let ok = check(&rig, &rig.key, Some(&root));
    let said = text(&ok.stdout);
    assert!(ok.status.success(), "{}", text(&ok.stderr));
    assert!(said.contains("profile pictures"), "{said}");
}
