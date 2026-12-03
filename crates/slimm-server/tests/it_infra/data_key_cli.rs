// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `slimm-server export-data-key` and `check-data-key`, run as the real binary.

use std::process::{Command, Output};

use slimm_server::data_key::DataKey;

use crate::identity_seed_sealing::{db_path, outside, rig};
use crate::support;

fn run(args: &[&str], envs: &[(&str, &str)]) -> Output {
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

fn text(bytes: &[u8]) -> String {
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
