// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Choosing the data key at startup: sources, precedence, the guards and the stale file.

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;

use super::*;
use crate::data_key::KEY_FILE_NAME;

struct Dir(PathBuf);

impl Dir {
    fn new() -> Self {
        let dir = std::env::temp_dir().join(format!("slimm-data-key-{}", uuid::Uuid::now_v7()));
        std::fs::create_dir_all(&dir).unwrap();
        Self(dir)
    }
    fn db(&self) -> String {
        self.0.join("slimm.db").to_str().unwrap().to_owned()
    }
    fn volume_file(&self) -> PathBuf {
        self.0.join(KEY_FILE_NAME)
    }
}

impl Drop for Dir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn b64(byte: u8) -> String {
    BASE64.encode([byte; 32])
}

fn inputs<'a>(db: &'a str, env_key: Option<&'a str>, key_file: Option<&'a str>) -> KeyInputs<'a> {
    KeyInputs {
        env_key,
        key_file,
        database_path: db,
        sealed_rows_exist: false,
        allow_new: false,
    }
}

async fn never_asked(_: &DataKey) -> anyhow::Result<Probe> {
    panic!("the rows were probed although no two sources disagree");
}

/// Opens only for the key whose every byte is `opens_for`.
fn opens_for(opens_for: u8) -> impl AsyncFn(&DataKey) -> anyhow::Result<Probe> {
    async move |key: &DataKey| {
        Ok(if key.to_base64() == b64(opens_for) {
            Probe::Opens
        } else {
            Probe::Fails
        })
    }
}

#[tokio::test]
async fn the_key_file_is_created_private_and_reused() {
    use std::os::unix::fs::PermissionsExt;
    let dir = Dir::new();
    let db = dir.db();
    let first = resolve(&inputs(&db, None, None), never_asked)
        .await
        .unwrap();
    let mode = std::fs::metadata(dir.volume_file())
        .unwrap()
        .permissions()
        .mode()
        & 0o777;
    assert_eq!(mode, 0o600);
    assert!(!first.source.outside_volume());

    let sealed = first.key.seal("u", "secret").unwrap();
    let second = resolve(&inputs(&db, None, None), never_asked)
        .await
        .unwrap();
    assert_eq!(second.key.open("u", &sealed).unwrap(), "secret");
}

#[tokio::test]
async fn a_key_file_left_empty_by_an_earlier_failed_write_is_replaced() {
    let dir = Dir::new();
    let db = dir.db();
    std::fs::write(dir.volume_file(), b"").unwrap();
    let mut sealed_inputs = inputs(&db, None, None);
    sealed_inputs.sealed_rows_exist = true;
    let refused = resolve(&sealed_inputs, never_asked).await.err().unwrap();
    assert!(refused.to_string().contains("SLIMM_DATA_KEY"), "{refused}");

    let loaded = resolve(&inputs(&db, None, None), never_asked)
        .await
        .unwrap();
    let sealed = loaded.key.seal("u", "secret").unwrap();
    let again = resolve(&inputs(&db, None, None), never_asked)
        .await
        .unwrap();
    assert_eq!(again.key.open("u", &sealed).unwrap(), "secret");
}

/// C3: a whitespace-only file holds no key, as the guard and the reader now agree, and with sealed
/// rows it is never removed, not even when a new key is allowed.
#[tokio::test]
async fn a_whitespace_key_file_with_sealed_rows_is_refused_and_left_alone() {
    for blank in ["\n", "  \n"] {
        let dir = Dir::new();
        let db = dir.db();
        std::fs::write(dir.volume_file(), blank).unwrap();
        let mut sealed = inputs(&db, None, None);
        sealed.sealed_rows_exist = true;
        for allow_new in [false, true] {
            sealed.allow_new = allow_new;
            let refused = resolve(&sealed, never_asked).await.err().unwrap();
            assert!(refused.to_string().contains("holds"), "{refused}");
            assert_eq!(std::fs::read_to_string(dir.volume_file()).unwrap(), blank);
        }

        let fresh = resolve(&inputs(&db, None, None), never_asked).await;
        assert!(
            fresh.is_ok(),
            "with nothing sealed a blank file is replaced"
        );
        assert_ne!(std::fs::read_to_string(dir.volume_file()).unwrap(), blank);
    }
}

#[tokio::test]
async fn a_whitespace_volume_file_beside_the_variable_is_not_a_stale_key() {
    let dir = Dir::new();
    std::fs::write(dir.volume_file(), "\n").unwrap();
    let env = b64(2);
    let loaded = resolve(&inputs(&dir.db(), Some(&env), None), never_asked)
        .await
        .unwrap();
    assert_eq!(loaded.stale_file, None);
    assert!(read_present(None, None, &dir.db()).unwrap().is_none());
    assert_eq!(std::fs::read_to_string(dir.volume_file()).unwrap(), "\n");
}

#[tokio::test]
async fn a_missing_key_with_sealed_rows_refuses_to_start_unless_opted_out() {
    let dir = Dir::new();
    let db = dir.db();
    let mut guarded = inputs(&db, None, None);
    guarded.sealed_rows_exist = true;
    let refused = resolve(&guarded, never_asked).await.err().unwrap();
    assert!(
        refused.to_string().contains("SLIMM_DATA_KEY_FILE"),
        "{refused}"
    );
    assert!(!dir.volume_file().exists(), "no key was invented");

    guarded.allow_new = true;
    resolve(&guarded, never_asked).await.unwrap();
    assert!(
        dir.volume_file().exists(),
        "the opt-out creates a fresh key"
    );

    guarded.allow_new = false;
    resolve(&guarded, never_asked)
        .await
        .expect("the file exists now");

    let env = b64(7);
    let mut by_env = inputs("/nonexistent/x.db", Some(&env), None);
    by_env.sealed_rows_exist = true;
    assert!(resolve(&by_env, never_asked).await.is_ok());
}

#[tokio::test]
async fn the_environment_key_wins_and_a_malformed_one_is_an_error() {
    let env = b64(7);
    let loaded = resolve(
        &inputs("/nonexistent/dir/slimm.db", Some(&env), None),
        never_asked,
    )
    .await
    .unwrap();
    assert_eq!(loaded.source, KeySource::Environment);
    assert!(loaded.stale_file.is_none());

    for bad in ["not-a-key".to_owned(), BASE64.encode([1u8; 16])] {
        let result = resolve(&inputs("x/slimm.db", Some(&bad), None), never_asked).await;
        assert!(result.is_err());
    }
}

#[tokio::test]
async fn the_key_file_variable_is_used_and_names_its_path_and_uid_when_unreadable() {
    let dir = Dir::new();
    let secrets = Dir::new();
    let file = secrets.0.join("data-key");
    std::fs::write(&file, format!("{}\n", b64(5))).unwrap();
    let path = file.to_str().unwrap();
    let loaded = resolve(&inputs(&dir.db(), None, Some(path)), never_asked)
        .await
        .unwrap();
    assert_eq!(loaded.source, KeySource::File(file.clone()));
    assert!(loaded.source.outside_volume());
    assert_eq!(loaded.key.to_base64(), b64(5));

    let missing = secrets.0.join("absent");
    let missing = missing.to_str().unwrap();
    let error = resolve(&inputs(&dir.db(), None, Some(missing)), never_asked)
        .await
        .err()
        .unwrap();
    let text = format!("{error:#}");
    assert!(text.contains(missing) && text.contains("65532"), "{text}");
    assert!(
        !dir.volume_file().exists(),
        "an unreadable variable never falls through to a new in-volume file"
    );
}

#[tokio::test]
async fn a_key_file_variable_inside_the_data_directory_still_counts_as_the_volume() {
    let dir = Dir::new();
    std::fs::write(dir.0.join("other.key"), b64(5)).unwrap();
    let path = dir.0.join("other.key");
    let loaded = resolve(
        &inputs(&dir.db(), None, Some(path.to_str().unwrap())),
        never_asked,
    )
    .await
    .unwrap();
    assert!(!loaded.source.outside_volume());
}

#[tokio::test]
async fn a_stale_differing_volume_file_is_ignored_and_reported_when_the_variable_opens_the_rows() {
    let dir = Dir::new();
    std::fs::write(dir.volume_file(), b64(1)).unwrap();
    let env = b64(2);
    let loaded = resolve(&inputs(&dir.db(), Some(&env), None), opens_for(2))
        .await
        .unwrap();
    assert_eq!(loaded.key.to_base64(), env);
    assert_eq!(loaded.stale_file, Some(dir.volume_file()));
}

#[tokio::test]
async fn the_start_fails_only_when_the_variable_fails_and_the_volume_file_opens() {
    let dir = Dir::new();
    std::fs::write(dir.volume_file(), b64(1)).unwrap();
    let env = b64(2);
    let swapped = resolve(&inputs(&dir.db(), Some(&env), None), opens_for(1)).await;
    let message = swapped.err().expect("a swapped pair is fatal").to_string();
    assert!(message.contains("swapped"), "{message}");

    let neither = resolve(&inputs(&dir.db(), Some(&env), None), opens_for(9)).await;
    assert!(
        neither.is_ok(),
        "when neither opens, the explicit variable stands"
    );
}

#[tokio::test]
async fn an_identical_volume_copy_beside_the_variable_is_reported_without_probing() {
    let dir = Dir::new();
    std::fs::write(dir.volume_file(), b64(2)).unwrap();
    let env = b64(2);
    let loaded = resolve(&inputs(&dir.db(), Some(&env), None), never_asked)
        .await
        .unwrap();
    assert_eq!(loaded.stale_file, Some(dir.volume_file()));
}

#[test]
fn the_checksum_is_stable_and_forgiving_about_how_it_is_typed() {
    let key = DataKey::from_bytes([3u8; 32]);
    let checksum = key.checksum();
    assert_eq!(checksum.len(), 9);
    assert_eq!(checksum, DataKey::from_bytes([3u8; 32]).checksum());
    assert_ne!(checksum, DataKey::from_bytes([4u8; 32]).checksum());
    assert!(key.checksum_matches(&checksum.to_uppercase().replace('-', " ")));
    assert!(!key.checksum_matches("0000-0000"));
}

#[test]
fn the_export_tool_reads_a_key_and_never_creates_one() {
    let dir = Dir::new();
    assert!(read_existing(None, None, &dir.db()).is_err());
    assert!(!dir.volume_file().exists());
    std::fs::write(dir.volume_file(), b64(6)).unwrap();
    let (key, source) = read_existing(None, None, &dir.db()).unwrap();
    assert_eq!(key.to_base64(), b64(6));
    assert!(!source.outside_volume());
}
