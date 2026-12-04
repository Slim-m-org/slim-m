// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `slimm-server import-emoji` writes through the media wiring the server uses: sealed and
//! recorded when sealing is on, and refused rather than written plain when it cannot load the key.

use std::path::{Path, PathBuf};
use std::process::{Command, Output};

use sha2::{Digest, Sha256};
use slimm_server::config::Config;
use slimm_server::data_key::DataKey;
use slimm_server::media::sealed_blob::BlobKeys;
use slimm_server::media::{BlobLedger, Media, Sealing, to_hex};
use slimm_server::store::Store;

use super::fixtures::{pack_dir, png, write};
use crate::support;

const MARKER: &[u8] = b"cli-sealing-marker";

struct Deployment {
    dir: PathBuf,
    store: Store,
    _guard: support::TestDirGuard,
}

impl Deployment {
    async fn new() -> Self {
        let (dir, guard) = support::TestDirGuard::new("slimm-emoji-cli-sealing");
        std::fs::create_dir_all(&dir).unwrap();
        let config = Config {
            port: 0,
            database_path: dir.join("slimm.db").to_string_lossy().into_owned(),
            hash_concurrency: 2,
            ..Config::default()
        };
        let pool = slimm_server::db::connect(&config).await.unwrap();
        Self {
            dir,
            store: Store::new(pool),
            _guard: guard,
        }
    }

    fn attachments(&self) -> PathBuf {
        self.dir.join("media").join("attachments")
    }

    fn files(&self) -> Vec<(String, Vec<u8>)> {
        let Ok(entries) = std::fs::read_dir(self.attachments()) else {
            return Vec::new();
        };
        entries
            .map(|entry| entry.unwrap())
            .filter(|entry| entry.path().is_file())
            .map(|entry| {
                let name = entry.file_name().to_string_lossy().into_owned();
                (name, std::fs::read(entry.path()).unwrap())
            })
            .collect()
    }

    fn import(&self, pack: &Path, envs: &[(&str, &str)]) -> Output {
        let mut command = Command::new(env!("CARGO_BIN_EXE_slimm-server"));
        command
            .arg("import-emoji")
            .arg(pack)
            .env_clear()
            .env("SLIMM_DATABASE_PATH", self.dir.join("slimm.db"))
            .env("SLIMM_ATTACHMENTS_DIR", self.dir.join("media"));
        for (name, value) in envs {
            command.env(name, value);
        }
        command.output().expect("run slimm-server import-emoji")
    }
}

fn holds(haystack: &[u8], needle: &[u8]) -> bool {
    haystack
        .windows(needle.len())
        .any(|window| window == needle)
}

fn text(output: &Output) -> String {
    String::from_utf8_lossy(&output.stderr).into_owned()
}

/// C12 and C13: every imported image lands under its keyed name with a ledger row, and an image
/// identical to an attachment already sealed adds no plain twin beside it.
#[tokio::test]
async fn with_sealing_on_the_import_writes_only_keyed_files_and_records_each() {
    let deployment = Deployment::new().await;
    let (secrets, _secrets_guard) = support::TestDirGuard::new("slimm-emoji-cli-key");
    std::fs::create_dir_all(&secrets).unwrap();
    let key = DataKey::ephemeral();
    let key_file = secrets.join("data.key");
    std::fs::write(&key_file, key.to_base64()).unwrap();
    let keys = BlobKeys::derive(&key);

    let uploaded = png(&[MARKER, b"uploaded"].concat());
    let uploaded_sha: [u8; 32] = Sha256::digest(&uploaded).into();
    let sealing = Sealing::with_keys(BlobKeys::derive(&key));
    sealing.set_enabled(true);
    let recorder = deployment.store.clone();
    let ledger = BlobLedger::new(move |change| {
        let store = recorder.clone();
        Box::pin(async move { store.apply_ledger_change(change).await })
    });
    Media::new(deployment.dir.join("media"), 1 << 20)
        .unwrap()
        .with_sealing(sealing)
        .with_ledger(ledger)
        .write_attachment(&to_hex(&uploaded_sha), uploaded.clone())
        .await
        .unwrap();

    let (pack, _pack_guard) = pack_dir();
    let fresh = png(&[MARKER, b"fresh"].concat());
    write(&pack, "fresh.png", &fresh);
    write(&pack, "twin.png", &uploaded);
    let output = deployment.import(
        &pack,
        &[
            ("SLIMM_BLOB_SEALING", "true"),
            ("SLIMM_DATA_KEY_FILE", key_file.to_str().unwrap()),
        ],
    );
    assert!(output.status.success(), "{}", text(&output));

    let fresh_sha: [u8; 32] = Sha256::digest(&fresh).into();
    let mut expected = vec![
        keys.stored_name(&fresh_sha),
        keys.stored_name(&uploaded_sha),
    ];
    expected.sort();
    let files = deployment.files();
    let mut names: Vec<String> = files.iter().map(|(name, _)| name.clone()).collect();
    names.sort();
    assert_eq!(names, expected, "only keyed names, and no plain twin");
    for (name, bytes) in &files {
        assert!(!holds(bytes, MARKER), "{name} holds plaintext");
    }
    let mut recorded: Vec<String> = deployment
        .store
        .sealed_blobs()
        .await
        .unwrap()
        .into_iter()
        .map(|(_, _, stored)| stored)
        .collect();
    recorded.sort();
    assert_eq!(recorded, expected);
}

/// C14: asked to seal with no key it can load, the import writes nothing rather than plaintext.
#[tokio::test]
async fn with_sealing_asked_for_and_no_key_the_import_refuses() {
    let deployment = Deployment::new().await;
    let (pack, _pack_guard) = pack_dir();
    write(&pack, "marker.png", &png(MARKER));

    let refused = deployment.import(&pack, &[("SLIMM_BLOB_SEALING", "true")]);
    assert!(!refused.status.success());
    assert!(text(&refused).contains("data key"), "{}", text(&refused));
    assert!(deployment.files().is_empty(), "something was written");
    assert!(
        deployment
            .store
            .list_custom_emoji()
            .await
            .unwrap()
            .is_empty()
    );
    assert!(
        !deployment.dir.join("slimm-data.key").exists(),
        "a tool never mints the key"
    );

    let plain = deployment.import(&pack, &[]);
    assert!(plain.status.success(), "{}", text(&plain));
    assert_eq!(deployment.files().len(), 1, "sealing off stays plain");
}
