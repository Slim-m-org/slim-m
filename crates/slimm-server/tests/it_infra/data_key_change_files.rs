// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A changed data key and the media files sealed under the old one: all of them move, a change cut
//! short goes on, and both keys are at hand until the last file is done.

use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

use sha2::{Digest, Sha256};
use slimm_server::blob_rekey;
use slimm_server::blob_sealing::media_for;
use slimm_server::config::Config;
use slimm_server::data_key::DataKey;
use slimm_server::data_key::source::KeySource;
use slimm_server::db::key_change::change;
use slimm_server::media::sealed_blob::BlobKeys;
use slimm_server::media::{BlobName, DAMAGED_SUFFIX, Media, Sealing, blob_store, from_hex, to_hex};
use slimm_server::store::{KeyOrigin, Store};
use sqlx::SqlitePool;

use crate::support::TestDirGuard;

const PICTURE: &str = "ada.webp";
const ARCHIVE: &str = "one.tar";

struct World {
    dir: PathBuf,
    config: Config,
    _guard: TestDirGuard,
}

impl World {
    fn new(name: &str) -> Self {
        let (dir, guard) = TestDirGuard::new(name);
        let config = Config {
            database_path: dir.join("slimm.db").to_str().unwrap().to_owned(),
            attachments_dir: dir.join("media").to_str().unwrap().to_owned(),
            blob_sealing: true,
            ..Config::default()
        };
        Self {
            dir,
            config,
            _guard: guard,
        }
    }

    /// What a server does with its files at a start.
    async fn start(&self, key: &DataKey) -> anyhow::Result<(SqlitePool, Store, Media)> {
        let pool = slimm_server::db::connect(&self.config).await?;
        let store = Store::new(pool.clone())
            .with_data_key(key.clone())
            .with_key_origin(KeyOrigin::of(&self.config, KeySource::Environment, None));
        blob_rekey::finish(&store, &self.config.attachments_dir).await?;
        store.admit_data_key(false).await?;
        let (media, _) = media_for(&self.config, &store).await?;
        Ok((pool, store, media))
    }

    fn media(&self, folder: &str) -> PathBuf {
        self.dir.join("media").join(folder)
    }

    /// Every kind of sealed file, under `key`. Answers the attachments.
    async fn fill(&self, key: &DataKey) -> Vec<String> {
        let (pool, store, media) = self.start(key).await.unwrap();
        let mut all = Vec::new();
        for n in 0..5_u8 {
            let bytes = content(n);
            let sha = Sha256::digest(&bytes);
            media
                .write_attachment(&to_hex(&sha), bytes.clone())
                .await
                .unwrap();
            let len = i64::try_from(bytes.len()).unwrap();
            store
                .store_attachment(&sha, len, "text/plain", "a.txt", None)
                .await
                .unwrap();
            all.push(to_hex(&sha));
        }
        let sealing = sealing(key);
        for (folder, name) in [
            ("avatars", PICTURE),
            ("exports", ARCHIVE),
            ("exports/two.work", "part"),
            ("previews", "a-preview"),
        ] {
            std::fs::create_dir_all(self.media(folder)).unwrap();
            let name = BlobName::Named(name);
            blob_store::write_sync(&self.media(folder), name, b"words", &sealing).unwrap();
        }
        std::fs::rename(
            self.media("previews/a-preview.sealed"),
            self.media("previews/a-preview"),
        )
        .unwrap();
        let damaged = self.media(&format!("attachments/x{DAMAGED_SUFFIX}"));
        std::fs::copy(self.media("avatars/ada.webp.sealed"), damaged).unwrap();
        let upload = self.media("uploads/0198a1c4-0000-7000-8000-000000000000");
        std::fs::create_dir_all(&upload).unwrap();
        std::fs::write(upload.join("data.sealed"), b"half of it").unwrap();
        store.close().await;
        pool.close().await;
        all
    }

    /// Everything reads under `key`, and nothing on the disk needs another one.
    async fn assert_whole(&self, key: &DataKey, all: &[String]) {
        let (pool, store, media) = self.start(key).await.unwrap();
        assert!(store.data_key_problems().await.unwrap().is_empty());
        for (n, hex) in all.iter().enumerate() {
            let bytes = media.read_attachment(hex).await.unwrap();
            assert_eq!(bytes, content(u8::try_from(n).unwrap()));
            let name =
                BlobKeys::derive(key).stored_name(&from_hex(hex).unwrap().try_into().unwrap());
            assert!(self.media("attachments").join(name).exists());
        }
        for (folder, name) in [
            ("avatars", PICTURE),
            ("exports", ARCHIVE),
            ("exports/two.work", "part"),
        ] {
            let mut blob =
                blob_store::open_sync(&self.media(folder), BlobName::Named(name), &sealing(key))
                    .unwrap();
            let mut text = String::new();
            std::io::Read::read_to_string(&mut blob, &mut text).unwrap();
            assert_eq!(text, "words", "{folder}");
        }
        let damaged = self.media(&format!("attachments/x{DAMAGED_SUFFIX}"));
        let damaged = blob_store::open_sealed_file(&damaged, &BlobKeys::derive(key)).unwrap();
        assert_eq!(damaged.read_all().unwrap(), b"words");
        assert_eq!(files(&self.media("attachments")), all.len() + 1);
        assert_eq!(files(&self.media("previews")), 0);
        assert_eq!(files(&self.media("uploads")), 0);
        store.close().await;
        pool.close().await;
    }
}

fn content(n: u8) -> Vec<u8> {
    vec![n; 70_000 + usize::from(n)]
}

fn sealing(key: &DataKey) -> Sealing {
    let sealing = Sealing::with_keys(BlobKeys::derive(key));
    sealing.set_enabled(true);
    sealing
}

fn files(dir: &Path) -> usize {
    std::fs::read_dir(dir).unwrap().count()
}

#[tokio::test(flavor = "multi_thread")]
async fn every_kind_of_sealed_file_moves_to_the_new_key() {
    let world = World::new("slimm-rekey-files");
    let (first, second, third) = (
        DataKey::ephemeral(),
        DataKey::ephemeral(),
        DataKey::ephemeral(),
    );
    let all = world.fill(&first).await;
    assert_eq!(
        change(&world.config, &first, &second, false)
            .await
            .unwrap()
            .files,
        0
    );
    assert!(world.start(&first).await.is_err());
    world.assert_whole(&second, &all).await;

    assert_eq!(
        change(&world.config, &second, &third, false)
            .await
            .unwrap()
            .files,
        0
    );
    // Said again, as after a kill at the very end.
    assert_eq!(
        change(&world.config, &second, &third, false)
            .await
            .unwrap()
            .files,
        0
    );
    world.assert_whole(&third, &all).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_change_cut_short_among_the_files_goes_on_at_the_start_or_when_said_again() {
    for says_again in [false, true] {
        let world = World::new("slimm-rekey-cut");
        let (old, new) = (DataKey::ephemeral(), DataKey::ephemeral());
        let all = world.fill(&old).await;
        let sha = from_hex(&all[2]).unwrap().try_into().unwrap();
        let stuck = world
            .media("attachments")
            .join(BlobKeys::derive(&old).stored_name(&sha));
        let allow = |mode| std::fs::set_permissions(&stuck, PermissionsExt::from_mode(mode));
        allow(0o000).unwrap();
        // The database has the new key by then, and some files the old one.
        assert!(change(&world.config, &old, &new, false).await.is_err());
        assert!(world.start(&old).await.is_err());
        allow(0o600).unwrap();
        if says_again {
            assert_eq!(
                change(&world.config, &old, &new, false)
                    .await
                    .unwrap()
                    .files,
                0
            );
        }
        world.assert_whole(&new, &all).await;
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_file_that_no_key_opens_is_left_and_told() {
    let world = World::new("slimm-rekey-damaged");
    let (old, new) = (DataKey::ephemeral(), DataKey::ephemeral());
    let all = world.fill(&old).await;
    let sha = from_hex(&all[1]).unwrap().try_into().unwrap();
    let path = world
        .media("attachments")
        .join(BlobKeys::derive(&old).stored_name(&sha));
    let mut bytes = std::fs::read(&path).unwrap();
    let last = bytes.len() - 1;
    bytes[last] ^= 1;
    std::fs::write(&path, &bytes).unwrap();
    assert_eq!(
        change(&world.config, &old, &new, false)
            .await
            .unwrap()
            .files,
        1
    );
    assert_eq!(std::fs::read(&path).unwrap(), bytes);
    let (_, _, media) = world.start(&new).await.unwrap();
    assert_eq!(media.read_attachment(&all[2]).await.unwrap(), content(2));
}
