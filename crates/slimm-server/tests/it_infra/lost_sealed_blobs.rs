// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A start that SLIMM_DATA_KEY_ALLOW_NEW lets run on a key that did not seal the attachments sets
//! their ledger rows aside instead of dropping them: the leak scan keeps the files, a new upload of
//! the same bytes cannot take over the row naming them, and the key that sealed them brings them
//! back. Each "start" here is the server's own key gate and media wiring over one database.

use std::time::{Duration, SystemTime};

use sha2::{Digest, Sha256};
use slimm_server::blob_sealing::media_for;
use slimm_server::blobs::collect_garbage;
use slimm_server::config::Config;
use slimm_server::data_key::DataKey;
use slimm_server::data_key::source::KeySource;
use slimm_server::media::preview::{BUCKETS, Variant};
use slimm_server::media::{Media, to_hex};
use slimm_server::store::{KeyAdmission, KeyOrigin, Store};
use sqlx::SqlitePool;

use crate::support;

const BYTES: &[u8] = b"an attachment sealed under the first key";

pub(crate) struct Deployment {
    config: Config,
    pub(crate) pool: SqlitePool,
    _guard: support::TestDirGuard,
}

impl Deployment {
    pub(crate) async fn new() -> Self {
        let (dir, guard) = support::TestDirGuard::new("slimm-lost-sealed-blobs");
        std::fs::create_dir_all(&dir).unwrap();
        let config = Config {
            port: 0,
            database_path: dir.join("slimm.db").to_string_lossy().into_owned(),
            attachments_dir: dir.join("media").to_string_lossy().into_owned(),
            blob_sealing: true,
            hash_concurrency: 2,
            ..Config::default()
        };
        let pool = slimm_server::db::connect(&config).await.unwrap();
        Self {
            config,
            pool,
            _guard: guard,
        }
    }

    pub(crate) async fn start(
        &self,
        key: &DataKey,
        allow_new: bool,
    ) -> anyhow::Result<(Store, Media, KeyAdmission)> {
        let store = Store::new(self.pool.clone())
            .with_data_key(key.clone())
            .with_key_origin(KeyOrigin::of(&self.config, KeySource::Environment, None));
        let admission = store.admit_data_key(allow_new).await?;
        let (media, _) = media_for(&self.config, &store).await?;
        Ok((store, media, admission))
    }

    async fn names(&self, table: &str) -> Vec<String> {
        sqlx::query_scalar(sqlx::AssertSqlSafe(format!(
            "SELECT stored_name FROM {table} ORDER BY stored_name"
        )))
        .fetch_all(&self.pool)
        .await
        .unwrap()
    }
}

fn on_disk(media: &Media, name: &str) -> bool {
    media.volume_dir().join(name).is_file()
}

#[tokio::test]
async fn a_new_key_allowed_over_sealed_attachments_destroys_none_of_them() {
    let deployment = Deployment::new().await;
    let (first, second) = (DataKey::ephemeral(), DataKey::ephemeral());
    let sha = Sha256::digest(BYTES);
    let hex = to_hex(&sha);

    let (store, media, _) = deployment.start(&first, false).await.unwrap();
    media.write_attachment(&hex, BYTES.to_vec()).await.unwrap();
    store
        .store_attachment(&sha, BYTES.len() as i64, "text/plain", "a.txt", None)
        .await
        .unwrap();
    let first_name = media.sealed_name(&hex).unwrap();

    let refused = deployment.start(&second, false).await.err().unwrap();
    assert!(refused.to_string().contains("does not open"), "{refused}");
    assert_eq!(
        deployment.names("sealed_blobs").await,
        vec![first_name.clone()]
    );

    let (store, media, admission) = deployment.start(&second, true).await.unwrap();
    assert_eq!(admission, KeyAdmission::AllowedNow);
    assert!(deployment.names("sealed_blobs").await.is_empty());
    assert_eq!(
        deployment.names("lost_sealed_blobs").await,
        vec![first_name.clone()]
    );
    let problems = store.data_key_problems().await.unwrap();
    assert!(
        problems.iter().any(|(subject, _)| *subject == "blobs_lost"),
        "{problems:?}"
    );

    media.write_attachment(&hex, BYTES.to_vec()).await.unwrap();
    let second_name = media.sealed_name(&hex).unwrap();
    assert_ne!(second_name, first_name);
    assert_eq!(
        deployment.names("sealed_blobs").await,
        vec![second_name.clone()]
    );
    assert_eq!(
        deployment.names("lost_sealed_blobs").await,
        vec![first_name.clone()]
    );

    let later = SystemTime::now() + Duration::from_secs(2 * 24 * 60 * 60);
    collect_garbage(&store, &media, later).await.unwrap();
    assert!(
        on_disk(&media, &first_name),
        "the scan took the old ciphertext"
    );
    assert!(on_disk(&media, &second_name));

    let (_, _, again) = deployment.start(&second, false).await.unwrap();
    assert_eq!(
        again,
        KeyAdmission::Opens,
        "set aside, the old rows no longer refuse it"
    );

    let (_, media, back) = deployment.start(&first, true).await.unwrap();
    assert_eq!(back, KeyAdmission::AllowedNow);
    assert_eq!(
        deployment.names("sealed_blobs").await,
        vec![first_name.clone()]
    );
    assert_eq!(
        deployment.names("lost_sealed_blobs").await,
        vec![second_name]
    );
    assert_eq!(media.read_attachment(&hex).await.unwrap(), BYTES);
}

/// A factor sealed under a lost key stays unopenable until cleared, so the allowance must outlive
/// the start that gave it, for that key alone, or every restart would need SLIMM_DATA_KEY_ALLOW_NEW.
#[tokio::test]
async fn an_allowed_key_starts_again_over_what_it_cannot_open_and_no_other_key_does() {
    let deployment = Deployment::new().await;
    let (first, second) = (DataKey::ephemeral(), DataKey::ephemeral());
    let (store, _, fresh) = deployment.start(&first, false).await.unwrap();
    assert_eq!(fresh, KeyAdmission::Opens);
    let ada = store.create_user("ada", "Ada").await.unwrap();
    store
        .begin_totp_enrolment(ada.id, "slim-m", "ada")
        .await
        .unwrap();

    assert!(deployment.start(&second, false).await.is_err());
    let admitted = |result: anyhow::Result<(Store, Media, KeyAdmission)>| result.unwrap().2;
    assert_eq!(
        admitted(deployment.start(&second, true).await),
        KeyAdmission::AllowedNow
    );
    assert_eq!(
        admitted(deployment.start(&second, false).await),
        KeyAdmission::AllowedEarlier
    );
    assert!(
        deployment
            .start(&DataKey::ephemeral(), false)
            .await
            .is_err(),
        "the allowance names one key"
    );

    store.clear_totp_factor(None, ada.id).await.unwrap();
    assert_eq!(
        admitted(deployment.start(&second, false).await),
        KeyAdmission::Opens
    );
    store
        .begin_totp_enrolment(ada.id, "slim-m", "ada")
        .await
        .unwrap();
    assert!(
        deployment.start(&second, false).await.is_err(),
        "the allowance went once the key opened every sealed row"
    );
}

/// A preview is named under its key like its attachment, so a key that cannot name it keeps it
/// while the ledger keeps that attachment aside, and only its attachment going lets it go.
#[tokio::test]
async fn a_new_key_keeps_the_previews_of_set_aside_attachments() {
    let deployment = Deployment::new().await;
    let (first, second) = (DataKey::ephemeral(), DataKey::ephemeral());
    let sha = Sha256::digest(BYTES);
    let hex = to_hex(&sha);
    let (store, media, _) = deployment.start(&first, false).await.unwrap();
    media.write_attachment(&hex, BYTES.to_vec()).await.unwrap();
    store
        .store_attachment(&sha, BYTES.len() as i64, "text/plain", "a.txt", None)
        .await
        .unwrap();
    let original = media.attachment_blob(&hex);
    media
        .previews()
        .resolve(&hex, &original, BUCKETS[0], Variant::Preview)
        .await
        .unwrap();
    let previews = preview_names(&media).await;
    assert_eq!(previews.len(), 1, "{previews:?}");
    assert!(previews[0].starts_with(&media.sealed_name(&hex).unwrap()));
    let later = SystemTime::now() + Duration::from_secs(2 * 24 * 60 * 60);

    let (store, media, _) = deployment.start(&second, true).await.unwrap();
    collect_garbage(&store, &media, later).await.unwrap();
    assert_eq!(
        preview_names(&media).await,
        previews,
        "a key that cannot name the preview took it"
    );

    let (store, media, back) = deployment.start(&first, false).await.unwrap();
    assert_eq!(back, KeyAdmission::Opens);
    collect_garbage(&store, &media, later).await.unwrap();
    assert_eq!(preview_names(&media).await, previews);

    sqlx::query("DELETE FROM attachments WHERE sha256 = ?")
        .bind(sha.to_vec())
        .execute(&deployment.pool)
        .await
        .unwrap();
    let (store, media, _) = deployment.start(&second, true).await.unwrap();
    collect_garbage(&store, &media, later).await.unwrap();
    assert!(preview_names(&media).await.is_empty());
}

async fn preview_names(media: &Media) -> Vec<String> {
    let mut names: Vec<String> = media
        .previews()
        .files()
        .await
        .unwrap()
        .into_iter()
        .map(|(name, _)| name)
        .collect();
    names.sort();
    names
}

#[tokio::test]
async fn a_set_aside_blob_whose_attachment_is_gone_is_dropped_and_its_file_reclaimed() {
    let deployment = Deployment::new().await;
    let (first, second) = (DataKey::ephemeral(), DataKey::ephemeral());
    let sha = Sha256::digest(BYTES);
    let hex = to_hex(&sha);
    let (store, media, _) = deployment.start(&first, false).await.unwrap();
    media.write_attachment(&hex, BYTES.to_vec()).await.unwrap();
    store
        .store_attachment(&sha, BYTES.len() as i64, "text/plain", "a.txt", None)
        .await
        .unwrap();
    let first_name = media.sealed_name(&hex).unwrap();

    let (store, media, _) = deployment.start(&second, true).await.unwrap();
    sqlx::query("DELETE FROM attachments WHERE sha256 = ?")
        .bind(sha.to_vec())
        .execute(&deployment.pool)
        .await
        .unwrap();
    let later = SystemTime::now() + Duration::from_secs(2 * 24 * 60 * 60);
    assert_eq!(collect_garbage(&store, &media, later).await.unwrap(), 1);
    assert!(!on_disk(&media, &first_name));

    deployment.start(&second, false).await.unwrap();
    assert!(deployment.names("lost_sealed_blobs").await.is_empty());
}
