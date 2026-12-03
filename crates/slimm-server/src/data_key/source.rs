// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Where the data key comes from at startup, and the rules for choosing between sources.
//!
//! Order: `SLIMM_DATA_KEY`, then `SLIMM_DATA_KEY_FILE`, then the file in the data volume. A source
//! that is set but unusable stops the start; it never falls through to the next one.

use std::path::{Path, PathBuf};

use anyhow::{Context, bail};

use super::{DataKey, create_key_file, key_file_path, key_file_present, parse_key};

/// The uid the server image runs as, named in the error for an unreadable key file.
const SERVER_UID: u32 = 65532;

/// Where the loaded key came from.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum KeySource {
    /// `SLIMM_DATA_KEY`.
    Environment,
    /// `SLIMM_DATA_KEY_FILE` pointing outside the data directory.
    File(PathBuf),
    /// A file inside the data directory: the default one, or `SLIMM_DATA_KEY_FILE` pointed there.
    VolumeFile(PathBuf),
}

impl KeySource {
    /// Whether a copy of the data volume cannot also hold the key.
    pub fn outside_volume(&self) -> bool {
        !matches!(self, Self::VolumeFile(_))
    }

    pub fn describe(&self) -> String {
        match self {
            Self::Environment => "SLIMM_DATA_KEY".to_owned(),
            Self::File(path) => format!("SLIMM_DATA_KEY_FILE ({})", path.display()),
            Self::VolumeFile(path) => format!("the data volume ({})", path.display()),
        }
    }
}

/// Whether a key opens the sealed rows the database holds.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Probe {
    NoRows,
    Opens,
    Fails,
}

pub struct KeyInputs<'a> {
    pub env_key: Option<&'a str>,
    pub key_file: Option<&'a str>,
    pub database_path: &'a str,
    pub sealed_rows_exist: bool,
    /// `SLIMM_DATA_KEY_ALLOW_NEW`: the operator's opt-out of the missing-key guard.
    pub allow_new: bool,
}

pub struct LoadedKey {
    pub key: DataKey,
    pub source: KeySource,
    /// A file in the data volume beside a key that came from elsewhere; deletable.
    pub stale_file: Option<PathBuf>,
}

/// Picks the key, probing sealed rows with a candidate only when two sources disagree.
pub async fn resolve(
    inputs: &KeyInputs<'_>,
    probe: impl AsyncFn(&DataKey) -> anyhow::Result<Probe>,
) -> anyhow::Result<LoadedKey> {
    let volume_path = key_file_path(inputs.database_path);
    let explicit = explicit_source(inputs, &volume_path)?;
    let Some((key, source)) = explicit else {
        return volume_key(inputs, &volume_path);
    };
    if matches!(source, KeySource::VolumeFile(_)) {
        return Ok(LoadedKey {
            key,
            source,
            stale_file: None,
        });
    }
    let stale_file = key_file_present(&volume_path).then(|| volume_path.clone());
    if let Some(path) = &stale_file {
        refuse_a_swapped_pair(&key, path, &probe).await?;
    }
    Ok(LoadedKey {
        key,
        source,
        stale_file,
    })
}

/// A volume file that differs from the variable's key is stale unless only it opens the rows.
async fn refuse_a_swapped_pair(
    key: &DataKey,
    volume_path: &Path,
    probe: &impl AsyncFn(&DataKey) -> anyhow::Result<Probe>,
) -> anyhow::Result<()> {
    let Ok(text) = std::fs::read_to_string(volume_path) else {
        return Ok(());
    };
    let Ok(volume_key) = parse_key(text.trim()) else {
        return Ok(());
    };
    if volume_key.to_base64() == key.to_base64() {
        return Ok(());
    }
    if probe(key).await? == Probe::Fails && probe(&volume_key).await? == Probe::Opens {
        bail!(
            "the key in SLIMM_DATA_KEY or SLIMM_DATA_KEY_FILE does not open the sealed rows in \
             this database, but {} does: the two are swapped. Put the key from {} in the variable \
             (or its file) and delete {}",
            volume_path.display(),
            volume_path.display(),
            volume_path.display()
        );
    }
    Ok(())
}

fn explicit_source(
    inputs: &KeyInputs<'_>,
    volume_path: &Path,
) -> anyhow::Result<Option<(DataKey, KeySource)>> {
    let from_env = inputs
        .env_key
        .map(str::trim)
        .filter(|raw| !raw.is_empty())
        .map(|raw| parse_key(raw).context("SLIMM_DATA_KEY"))
        .transpose()?;
    let from_file = inputs
        .key_file
        .map(str::trim)
        .filter(|path| !path.is_empty())
        .map(|path| read_key_file(Path::new(path)))
        .transpose()?;
    match (from_env, from_file) {
        (Some(env), Some((file, _))) if env.to_base64() != file.to_base64() => bail!(
            "SLIMM_DATA_KEY and SLIMM_DATA_KEY_FILE hold different keys; set only one of them"
        ),
        (Some(env), _) => Ok(Some((env, KeySource::Environment))),
        (None, Some((file, path))) => {
            let source = if in_volume(&path, volume_path) {
                KeySource::VolumeFile(path)
            } else {
                KeySource::File(path)
            };
            Ok(Some((file, source)))
        }
        (None, None) => Ok(None),
    }
}

fn read_key_file(path: &Path) -> anyhow::Result<(DataKey, PathBuf)> {
    let text = std::fs::read_to_string(path).with_context(|| {
        format!(
            "SLIMM_DATA_KEY_FILE is set to {} but it cannot be read; the server runs as uid \
             {SERVER_UID} and the file must be readable by that uid",
            path.display()
        )
    })?;
    let key = parse_key(text.trim())
        .with_context(|| format!("SLIMM_DATA_KEY_FILE {}", path.display()))?;
    Ok((key, path.to_owned()))
}

fn in_volume(path: &Path, volume_key_path: &Path) -> bool {
    let canonical = |p: &Path| std::fs::canonicalize(p).unwrap_or_else(|_| p.to_owned());
    let dir = volume_key_path.parent().unwrap_or_else(|| Path::new("."));
    canonical(path).starts_with(canonical(dir))
}

/// The key file beside the database, created on a first start.
fn volume_key(inputs: &KeyInputs<'_>, path: &Path) -> anyhow::Result<LoadedKey> {
    let source = KeySource::VolumeFile(path.to_owned());
    let missing = !key_file_present(path);
    if inputs.sealed_rows_exist && !inputs.allow_new && missing {
        bail!(
            "two-factor, module or identity secrets are sealed in the database but neither \
             SLIMM_DATA_KEY, SLIMM_DATA_KEY_FILE nor {} exists; restore the key that was backed up \
             with this database. If it is gone, clear every factor with `slimm-server clear-totp \
             <username>`, re-enter module secrets, and start once with SLIMM_DATA_KEY_ALLOW_NEW=1 \
             (which also gives this server a new identity)",
            path.display()
        );
    }
    let key = match std::fs::read_to_string(path) {
        Ok(text) if text.trim().is_empty() => {
            std::fs::remove_file(path).with_context(|| path.display().to_string())?;
            create_key_file(path)?
        }
        Ok(text) => parse_key(text.trim()).with_context(|| path.display().to_string())?,
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => create_key_file(path)?,
        Err(err) => return Err(err).with_context(|| path.display().to_string()),
    };
    Ok(LoadedKey {
        key,
        source,
        stale_file: None,
    })
}

/// Reads the key a running server would use without ever creating one, for the key tools.
pub fn read_existing(
    env_key: Option<&str>,
    key_file: Option<&str>,
    database_path: &str,
) -> anyhow::Result<(DataKey, KeySource)> {
    let volume_path = key_file_path(database_path);
    let inputs = KeyInputs {
        env_key,
        key_file,
        database_path,
        sealed_rows_exist: false,
        allow_new: false,
    };
    if let Some(found) = explicit_source(&inputs, &volume_path)? {
        return Ok(found);
    }
    let (key, path) = read_key_file(&volume_path).map_err(|err| {
        err.context(format!(
            "no data key: SLIMM_DATA_KEY and SLIMM_DATA_KEY_FILE are unset and {} is unreadable",
            volume_path.display()
        ))
    })?;
    Ok((key, KeySource::VolumeFile(path)))
}

#[cfg(test)]
mod tests {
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

    fn inputs<'a>(
        db: &'a str,
        env_key: Option<&'a str>,
        key_file: Option<&'a str>,
    ) -> KeyInputs<'a> {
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
    async fn a_stale_differing_volume_file_is_ignored_and_reported_when_the_variable_opens_the_rows()
     {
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
}
