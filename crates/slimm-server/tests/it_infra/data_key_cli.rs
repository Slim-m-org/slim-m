// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `slimm-server export-data-key` and `check-data-key`, run as the real binary.

use std::os::unix::fs::PermissionsExt;
use std::path::Path;
use std::process::{Command, Output};

use slimm_server::data_key::DataKey;
use sqlx::sqlite::SqliteConnectOptions;

use crate::identity_seed_sealing::{db_path, outside, rig};
use crate::support;

pub(crate) fn run(args: &[&str], envs: &[(&str, &str)]) -> Output {
    let mut command = Command::new(env!("CARGO_BIN_EXE_slimm-server"));
    command
        .args(args)
        .env_remove("SLIMM_DATA_KEY")
        .env_remove("SLIMM_DATA_KEY_FILE")
        .env("SLIMM_PORT", "0");
    for (name, value) in envs {
        command.env(name, value);
    }
    command.output().expect("run slimm-server")
}

pub(crate) fn text(bytes: &[u8]) -> String {
    String::from_utf8_lossy(bytes).into_owned()
}

#[test]
fn export_prints_the_key_and_its_checksum_and_never_creates_one() {
    let (dir, _guard) = support::TestDirGuard::new("slimm-export-key");
    std::fs::create_dir_all(&dir).unwrap();
    let db = dir.join("slimm.db");
    let envs = [("SLIMM_DATABASE_PATH", db.to_str().unwrap())];

    let missing = run(&["export-data-key"], &envs);
    assert!(!missing.status.success());
    assert!(
        !dir.join("slimm-data.key").exists(),
        "export invented a key"
    );

    let key = DataKey::ephemeral();
    std::fs::write(dir.join("slimm-data.key"), key.to_base64()).unwrap();
    let out = run(&["export-data-key"], &envs);
    assert!(out.status.success(), "{}", text(&out.stderr));
    assert_eq!(text(&out.stdout).trim(), key.to_base64());
    assert!(text(&out.stderr).contains(&key.checksum()));
    assert!(
        !text(&out.stdout).contains(&key.checksum()),
        "the checksum must stay out of stdout"
    );

    let by_env = DataKey::ephemeral();
    let out = run(
        &["export-data-key"],
        &[envs[0], ("SLIMM_DATA_KEY", &by_env.to_base64())],
    );
    assert_eq!(text(&out.stdout).trim(), by_env.to_base64());
}

#[tokio::test]
async fn check_opens_a_sealed_database_only_with_its_own_key() {
    let rig = rig(outside()).await;
    rig.store.seal_identity_seed_if_recoverable().await.unwrap();
    rig.pool.close().await;
    let db = db_path(&rig.dir);

    let good = rig.dir.join("good.key");
    std::fs::write(&good, rig.key.to_base64()).unwrap();
    let bad = rig.dir.join("bad.key");
    std::fs::write(&bad, DataKey::ephemeral().to_base64()).unwrap();
    let check = |key: &std::path::Path| {
        run(
            &[
                "check-data-key",
                "--db",
                db.to_str().unwrap(),
                "--key-file",
                key.to_str().unwrap(),
            ],
            &[],
        )
    };

    let ok = check(&good);
    assert!(ok.status.success(), "{}", text(&ok.stderr));
    let refused = check(&bad);
    assert!(!refused.status.success());
    assert!(
        text(&refused.stderr).contains("does not open"),
        "{}",
        text(&refused.stderr)
    );

    let incomplete = run(&["check-data-key", "--db", db.to_str().unwrap()], &[]);
    assert!(!incomplete.status.success());
}

fn check(db: &Path, key: &Path) -> Output {
    run(
        &[
            "check-data-key",
            "--db",
            db.to_str().unwrap(),
            "--key-file",
            key.to_str().unwrap(),
        ],
        &[],
    )
}

/// Factors the file itself holds, read the way the check read it before it looked at the WAL.
async fn factors_in_the_file(db: &Path) -> i64 {
    let options = SqliteConnectOptions::new()
        .filename(db)
        .read_only(true)
        .immutable(true);
    let pool = sqlx::SqlitePool::connect_with(options).await.unwrap();
    let count = sqlx::query_scalar("SELECT COUNT(*) FROM user_totp_factors")
        .fetch_one(&pool)
        .await
        .unwrap();
    pool.close().await;
    count
}

/// A factor written while the server runs sits in the WAL until a checkpoint; the start gate
/// reads it there, so the check must too, or it says ok for a key the server would refuse.
#[tokio::test]
async fn check_reads_sealed_rows_the_wal_still_holds() {
    let rig = rig(outside()).await;
    sqlx::query("PRAGMA wal_checkpoint(TRUNCATE)")
        .execute(&rig.pool)
        .await
        .unwrap();
    let ada = rig.store.create_user("ada", "Ada").await.unwrap();
    rig.store
        .begin_totp_enrolment(ada.id, "slim-m", "ada")
        .await
        .unwrap();
    let db = db_path(&rig.dir);
    assert_eq!(
        factors_in_the_file(&db).await,
        0,
        "the factor must be in the WAL only"
    );
    let stranger = DataKey::ephemeral();
    let gate = rig.store.clone().with_data_key(stranger.clone());
    assert!(gate.admit_data_key_for_tool().await.is_err());

    let good = rig.dir.join("good.key");
    std::fs::write(&good, rig.key.to_base64()).unwrap();
    let bad = rig.dir.join("bad.key");
    std::fs::write(&bad, stranger.to_base64()).unwrap();
    let refused = check(&db, &bad);
    assert!(!refused.status.success(), "{}", text(&refused.stdout));
    assert!(
        text(&refused.stderr).contains("does not open"),
        "{}",
        text(&refused.stderr)
    );
    let ok = check(&db, &good);
    assert!(ok.status.success(), "{}", text(&ok.stderr));
    assert!(text(&ok.stdout).contains("opens"), "{}", text(&ok.stdout));
}

/// As whoever hosts servers hands the key over, which leaves it in no file and no environment.
#[tokio::test]
async fn the_portals_links_are_listed_from_an_encrypted_database() {
    let (dir, _guard) = support::TestDirGuard::new("slimm-links-sealed");
    std::fs::create_dir_all(&dir).unwrap();
    let key = DataKey::ephemeral();
    let key_file = dir.join("handed.key");
    std::fs::write(&key_file, key.to_base64()).unwrap();
    std::fs::set_permissions(&key_file, std::fs::Permissions::from_mode(0o600)).unwrap();
    std::fs::create_dir_all(dir.join("data")).unwrap();
    let config = slimm_server::config::Config {
        database_path: dir.join("data/slimm.db").to_str().unwrap().to_owned(),
        data_key_file: Some(key_file.to_str().unwrap().to_owned()),
        database_sealing: true,
        ..slimm_server::config::Config::default()
    };
    let pool = slimm_server::db::open_settled(&config).await.unwrap().pool;
    pool.close().await;
    let out = tokio::process::Command::new("sh")
        .args([
            "-c",
            "exec 5<\"$1\"; exec \"$2\" portal-links 2026-01-01",
            "sh",
        ])
        .arg(&key_file)
        .arg(env!("CARGO_BIN_EXE_slimm-server"))
        .env_remove("SLIMM_DATA_KEY")
        .env("SLIMM_DATA_KEY_FD", "5")
        .env("SLIMM_DATABASE_SEALING", "true")
        .env("SLIMM_DATABASE_PATH", &config.database_path)
        .output()
        .await
        .unwrap();
    assert!(out.status.success(), "{}", text(&out.stderr));
}
