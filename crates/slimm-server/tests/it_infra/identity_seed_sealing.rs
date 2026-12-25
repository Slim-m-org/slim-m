// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The identity seed sealed under the data key: only once the key is recoverable, with no raw
//! copy left on disk, and with every derived key unchanged (sealed-transport plan 3.9).

use std::path::{Path, PathBuf};
use std::time::Duration;

use slimm_server::config::Config;
use slimm_server::data_key::DataKey;
use slimm_server::data_key::source::KeySource;
use slimm_server::identity::{derived_key, purpose};
use slimm_server::store::{KeyOrigin, SealOutcome, Store};
use sqlx::{Connection, SqlitePool};

use crate::support;

pub struct Rig {
    pub dir: PathBuf,
    pub pool: SqlitePool,
    pub store: Store,
    pub key: DataKey,
    _guard: support::TestDirGuard,
}

pub fn db_path(dir: &Path) -> PathBuf {
    dir.join("slimm.db")
}

pub async fn open(
    dir: &Path,
    key: &DataKey,
    source: KeySource,
    keep_copies: bool,
) -> (SqlitePool, Store) {
    let config = Config {
        port: 0,
        database_path: db_path(dir).to_string_lossy().into_owned(),
        hash_concurrency: 2,
        ..Config::default()
    };
    let pool = slimm_server::db::connect(&config).await.unwrap();
    let store = Store::new(pool.clone())
        .with_data_key(key.clone())
        .with_key_origin(KeyOrigin {
            source,
            stale_file: None,
            database_path: db_path(dir),
            keep_db_copies: keep_copies,
        });
    (pool, store)
}

pub async fn rig(source: KeySource) -> Rig {
    rig_keeping(source, false).await
}

async fn rig_keeping(source: KeySource, keep_copies: bool) -> Rig {
    let (dir, guard) = support::TestDirGuard::new("slimm-seed-seal");
    std::fs::create_dir_all(&dir).unwrap();
    let key = DataKey::ephemeral();
    let (pool, store) = open(&dir, &key, source, keep_copies).await;
    store.server_identity().await.unwrap();
    Rig {
        dir,
        pool,
        store,
        key,
        _guard: guard,
    }
}

pub fn outside() -> KeySource {
    KeySource::Environment
}

fn in_volume() -> KeySource {
    KeySource::VolumeFile(PathBuf::from("/data/slimm-data.key"))
}

async fn raw_seed(pool: &SqlitePool) -> Vec<u8> {
    sqlx::query_scalar("SELECT secret_key FROM server_identity WHERE id = 1")
        .fetch_one(pool)
        .await
        .unwrap()
}

async fn every_derived_key(pool: &SqlitePool, key: &DataKey) -> Vec<[u8; 32]> {
    let mut keys = Vec::new();
    for what in purpose::ALL {
        keys.push(derived_key(pool, key, what).await.unwrap());
    }
    keys
}

fn files_holding(dir: &Path, needle: &[u8]) -> Vec<String> {
    std::fs::read_dir(dir)
        .unwrap()
        .filter_map(Result::ok)
        .filter(|entry| entry.path().is_file())
        .filter(|entry| {
            let bytes = std::fs::read(entry.path()).unwrap();
            bytes.windows(needle.len()).any(|window| window == needle)
        })
        .map(|entry| entry.file_name().to_string_lossy().into_owned())
        .collect()
}

fn copy_database(from: &Path, to: &Path) {
    std::fs::create_dir_all(to).unwrap();
    for suffix in ["", "-wal", "-shm"] {
        let name = format!("slimm.db{suffix}");
        if from.join(&name).exists() {
            std::fs::copy(from.join(&name), to.join(&name)).unwrap();
        }
    }
}

#[tokio::test]
async fn the_seed_stays_raw_while_the_key_lives_only_in_the_volume() {
    let rig = rig(in_volume()).await;
    let before = every_derived_key(&rig.pool, &rig.key).await;

    assert_eq!(
        rig.store.seal_identity_seed_if_recoverable().await.unwrap(),
        SealOutcome::KeyNotRecoverable
    );
    assert!(!rig.store.has_sealed_identity_seed().await.unwrap());

    let (copy_dir, _copy_guard) = support::TestDirGuard::new("slimm-seed-copy");
    copy_database(&rig.dir, &copy_dir);
    let (pool, store) = open(&copy_dir, &DataKey::ephemeral(), in_volume(), false).await;
    assert_eq!(
        every_derived_key(&pool, &DataKey::ephemeral()).await,
        before,
        "a database-only restore keeps the server identity"
    );
    let (identity, _) = store.sign_identity_proof(b"challenge").await.unwrap();
    assert_eq!(
        identity.public_key(),
        rig.store.server_identity().await.unwrap().public_key()
    );
}

#[tokio::test]
async fn sealing_changes_no_derived_key_and_leaves_no_seed_on_disk() {
    let rig = rig(outside()).await;
    let seed = raw_seed(&rig.pool).await;
    let before = every_derived_key(&rig.pool, &rig.key).await;
    assert!(
        !files_holding(&rig.dir, &seed).is_empty(),
        "the raw seed is on disk before sealing, so the scan below can fail"
    );

    assert_eq!(
        rig.store.seal_identity_seed_if_recoverable().await.unwrap(),
        SealOutcome::Sealed
    );

    assert_eq!(every_derived_key(&rig.pool, &rig.key).await, before);
    assert_eq!(raw_seed(&rig.pool).await, vec![0u8; 32]);
    assert!(
        files_holding(&rig.dir, &seed).is_empty(),
        "the seed is still in {:?}",
        files_holding(&rig.dir, &seed)
    );
    assert!(rig.store.has_sealed_secrets().await.unwrap());
}

#[tokio::test]
async fn a_reader_holding_the_log_does_not_stop_sealing_and_the_truncation_follows() {
    let rig = rig(outside()).await;
    let seed = raw_seed(&rig.pool).await;
    let mut reader =
        sqlx::SqliteConnection::connect(&format!("sqlite://{}", db_path(&rig.dir).display()))
            .await
            .unwrap();
    sqlx::query("BEGIN").execute(&mut reader).await.unwrap();
    sqlx::query("SELECT * FROM server_identity")
        .fetch_all(&mut reader)
        .await
        .unwrap();

    assert_eq!(
        rig.store.seal_identity_seed_if_recoverable().await.unwrap(),
        SealOutcome::Sealed
    );

    sqlx::query("COMMIT").execute(&mut reader).await.unwrap();
    rig.store.seal_identity_seed_if_recoverable().await.unwrap();
    assert!(
        files_holding(&rig.dir, &seed).is_empty(),
        "the seed is still in {:?}",
        files_holding(&rig.dir, &seed)
    );
}

/// The held write lock lets both calls read the raw seed before either one seals it.
#[tokio::test]
async fn overlapping_seals_leave_the_owed_truncation_for_the_next_pass() {
    let rig = rig(outside()).await;
    let seed = raw_seed(&rig.pool).await;
    let url = format!("sqlite://{}", db_path(&rig.dir).display());
    let mut reader = sqlx::SqliteConnection::connect(&url).await.unwrap();
    sqlx::query("BEGIN").execute(&mut reader).await.unwrap();
    sqlx::query("SELECT * FROM server_identity")
        .fetch_all(&mut reader)
        .await
        .unwrap();
    let mut writer = sqlx::SqliteConnection::connect(&url).await.unwrap();
    sqlx::query("BEGIN IMMEDIATE")
        .execute(&mut writer)
        .await
        .unwrap();

    let (one, two, ()) = tokio::join!(
        rig.store.seal_identity_seed_if_recoverable(),
        rig.store.seal_identity_seed_if_recoverable(),
        async {
            tokio::time::sleep(Duration::from_millis(500)).await;
            sqlx::query("COMMIT").execute(&mut writer).await.unwrap();
        },
    );
    let outcomes = [one.unwrap(), two.unwrap()];
    assert!(outcomes.contains(&SealOutcome::Sealed), "{outcomes:?}");
    assert!(
        outcomes.contains(&SealOutcome::NothingToSeal),
        "{outcomes:?}"
    );

    sqlx::query("COMMIT").execute(&mut reader).await.unwrap();
    rig.store.seal_identity_seed_if_recoverable().await.unwrap();
    assert!(
        files_holding(&rig.dir, &seed).is_empty(),
        "the seed is still in {:?}",
        files_holding(&rig.dir, &seed)
    );
}

#[tokio::test]
async fn a_database_copy_and_a_fresh_key_cannot_sign_a_handshake() {
    let rig = rig(outside()).await;
    let (pinned, _) = rig.store.sign_identity_proof(b"c").await.unwrap();
    rig.store.seal_identity_seed_if_recoverable().await.unwrap();

    let (copy_dir, _copy_guard) = support::TestDirGuard::new("slimm-seed-copy");
    copy_database(&rig.dir, &copy_dir);
    let (pool, stranger) = open(&copy_dir, &DataKey::ephemeral(), outside(), false).await;
    assert!(stranger.sign_identity_proof(b"c").await.is_err());
    assert!(
        derived_key(&pool, &DataKey::ephemeral(), purpose::DOWNLOAD_LINK)
            .await
            .is_err()
    );

    let (holder_pool, holder) = open(&copy_dir, &rig.key, outside(), false).await;
    let (identity, _) = holder.sign_identity_proof(b"c").await.unwrap();
    assert_eq!(identity.public_key(), pinned.public_key());
    drop(holder_pool);
}

#[tokio::test]
async fn sealing_waits_for_the_copy_made_before_an_update() {
    let rig = rig(outside()).await;
    let copy = "pre-update/slimm-step0227-for200-20261224T120000Z.db";
    std::fs::create_dir(rig.dir.join("pre-update")).unwrap();
    std::fs::write(rig.dir.join(copy), b"old").unwrap();

    let waiting = rig.store.seal_identity_seed_if_recoverable().await.unwrap();

    assert_eq!(waiting, SealOutcome::StrayCopies(vec![copy.to_owned()]));
}

#[tokio::test]
async fn sealing_waits_for_old_database_copies_unless_they_are_kept() {
    let rig = rig(outside()).await;
    std::fs::write(rig.dir.join("slimm.db.bak-tickets"), b"old").unwrap();

    let waiting = rig.store.seal_identity_seed_if_recoverable().await.unwrap();
    assert_eq!(
        waiting,
        SealOutcome::StrayCopies(vec!["slimm.db.bak-tickets".to_owned()])
    );
    let problems = rig.store.data_key_problems().await.unwrap();
    assert!(problems.iter().any(|(subject, detail)| {
        *subject == "stray_copies" && detail.contains("slimm.db.bak-tickets")
    }));

    std::fs::remove_file(rig.dir.join("slimm.db.bak-tickets")).unwrap();
    assert_eq!(
        rig.store.seal_identity_seed_if_recoverable().await.unwrap(),
        SealOutcome::Sealed
    );

    let kept = rig_keeping(outside(), true).await;
    std::fs::write(kept.dir.join("slimm.db.before-restore-1"), b"old").unwrap();
    assert_eq!(
        kept.store
            .seal_identity_seed_if_recoverable()
            .await
            .unwrap(),
        SealOutcome::Sealed
    );
}

#[tokio::test]
async fn confirming_the_export_makes_a_volume_key_recoverable() {
    let rig = rig(in_volume()).await;
    assert!(!rig.store.data_key_recoverable().await.unwrap());
    let problems = rig.store.data_key_problems().await.unwrap();
    assert!(problems.iter().any(|(subject, _)| *subject == "volume"));

    assert!(
        !rig.store
            .confirm_data_key_export("0000-0000")
            .await
            .unwrap()
    );
    assert!(!rig.store.data_key_recoverable().await.unwrap());

    assert!(
        rig.store
            .confirm_data_key_export(&rig.key.checksum())
            .await
            .unwrap()
    );
    assert!(rig.store.data_key_recoverable().await.unwrap());
    assert_eq!(
        rig.store.seal_identity_seed_if_recoverable().await.unwrap(),
        SealOutcome::Sealed
    );
    let problems = rig.store.data_key_problems().await.unwrap();
    assert!(problems.iter().all(|(subject, _)| *subject != "volume"));
}

#[tokio::test]
async fn a_confirmation_for_another_key_does_not_count() {
    let rig = rig(in_volume()).await;
    rig.store
        .confirm_data_key_export(&rig.key.checksum())
        .await
        .unwrap();

    let other = Store::new(rig.pool.clone())
        .with_data_key(DataKey::ephemeral())
        .with_key_origin(KeyOrigin {
            source: in_volume(),
            stale_file: None,
            database_path: db_path(&rig.dir),
            keep_db_copies: false,
        });
    assert!(!other.data_key_recoverable().await.unwrap());
}

#[tokio::test]
async fn a_binary_from_before_the_migration_refuses_a_database_that_applied_it() {
    let rig = rig(outside()).await;
    let old = rig.dir.join("old-migrations");
    std::fs::create_dir_all(&old).unwrap();
    for entry in std::fs::read_dir("./migrations").unwrap().flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        if name.ends_with(".sql") && !name.starts_with("0228_") {
            std::fs::copy(entry.path(), old.join(&name)).unwrap();
        }
    }
    let migrator = sqlx::migrate::Migrator::new(old.as_path()).await.unwrap();
    let refused = migrator.run(&rig.pool).await.expect_err("must refuse");
    assert!(refused.to_string().contains("228"), "{refused}");
}

#[tokio::test]
async fn a_new_identity_after_a_lost_key_is_announced_with_its_fingerprint() {
    let rig = rig(outside()).await;
    let old = rig.store.server_identity().await.unwrap();
    rig.store.seal_identity_seed_if_recoverable().await.unwrap();

    let lost = Store::new(rig.pool.clone())
        .with_data_key(DataKey::ephemeral())
        .with_key_origin(KeyOrigin {
            source: outside(),
            stale_file: None,
            database_path: db_path(&rig.dir),
            keep_db_copies: false,
        });
    let refused = lost.reconcile_identity_seed(false).await.err().unwrap();
    assert!(
        refused.to_string().contains("SLIMM_DATA_KEY_ALLOW_NEW"),
        "{refused}"
    );

    let fresh = lost.reconcile_identity_seed(true).await.unwrap().unwrap();
    assert_ne!(fresh.public_key(), old.public_key());
    assert_eq!(
        lost.server_identity().await.unwrap().public_key(),
        fresh.public_key()
    );
    assert!(lost.sign_identity_proof(b"c").await.is_ok());
    let problems = lost.data_key_problems().await.unwrap();
    let alert = problems
        .iter()
        .find(|(s, _)| *s == "identity_reminted")
        .unwrap();
    assert!(alert.1.contains(&fresh.fingerprint_hex()), "{}", alert.1);
    assert!(lost.reconcile_identity_seed(true).await.unwrap().is_none());
}

#[tokio::test]
async fn a_retry_of_the_owed_truncation_never_stalls_a_writer() {
    let rig = rig(outside()).await;
    let mut reader =
        sqlx::SqliteConnection::connect(&format!("sqlite://{}", db_path(&rig.dir).display()))
            .await
            .unwrap();
    sqlx::query("BEGIN").execute(&mut reader).await.unwrap();
    sqlx::query("SELECT * FROM server_identity")
        .fetch_all(&mut reader)
        .await
        .unwrap();
    rig.store.seal_identity_seed_if_recoverable().await.unwrap();

    let started = std::time::Instant::now();
    let retry = rig.store.seal_identity_seed_if_recoverable();
    let write = async {
        sqlx::query("INSERT OR REPLACE INTO server_meta (key, value) VALUES ('probe', '1')")
            .execute(&rig.pool)
            .await
            .unwrap();
        started.elapsed()
    };
    let (outcome, write_took) = tokio::join!(retry, write);
    outcome.unwrap();

    assert!(
        started.elapsed() < std::time::Duration::from_millis(500),
        "the retry waited {:?}",
        started.elapsed()
    );
    assert!(write_took < std::time::Duration::from_millis(500));
}
