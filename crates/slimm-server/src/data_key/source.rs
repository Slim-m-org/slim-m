// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Where the data key comes from at startup, and the rules for choosing between sources.
//!
//! Order: `SLIMM_DATA_KEY`, then `SLIMM_DATA_KEY_FILE`, then the file in the data volume. A source
//! that is set but unusable stops the start; it never falls through to the next one.

use std::path::{Path, PathBuf};

use anyhow::{Context, bail};

use super::{DataKey, create_key_file, key_file_path, key_file_present, key_file_text, parse_key};

/// The uid the server image runs as, named in the error for an unreadable key file.
const SERVER_UID: u32 = 65532;

/// Where the loaded key came from.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum KeySource {
    /// `SLIMM_DATA_KEY`, or a descriptor (`SLIMM_DATA_KEY_FD`).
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
            Self::Environment => "SLIMM_DATA_KEY or SLIMM_DATA_KEY_FD".to_owned(),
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
    let Ok(text) = tokio::fs::read_to_string(volume_path).await else {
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
    let key = match key_file_text(path).with_context(|| path.display().to_string())? {
        Some(text) => parse_key(text.trim()).with_context(|| path.display().to_string())?,
        None => new_volume_key(inputs, path)?,
    };
    Ok(LoadedKey {
        key,
        source: KeySource::VolumeFile(path.to_owned()),
        stale_file: None,
    })
}

/// A key for a volume whose file holds none. Sealed rows refuse it unless a new key is allowed,
/// and even then a file with anything in it is the operator's to remove, never this function's.
fn new_volume_key(inputs: &KeyInputs<'_>, path: &Path) -> anyhow::Result<DataKey> {
    if inputs.sealed_rows_exist && !inputs.allow_new {
        bail!(
            "secrets or attachments are sealed in the database but neither SLIMM_DATA_KEY, \
             SLIMM_DATA_KEY_FILE nor {} holds a key; restore the key that was backed up with this \
             database. If it is gone, clear every factor with `slimm-server clear-totp \
             <username>`, re-enter module secrets, and start once with SLIMM_DATA_KEY_ALLOW_NEW=1 \
             (which also gives this server a new identity)",
            path.display()
        );
    }
    let left_over = std::fs::metadata(path).ok().map(|meta| meta.len());
    if inputs.sealed_rows_exist && left_over.is_some_and(|len| len > 0) {
        bail!(
            "{} holds no key, only whitespace, and the database has sealed rows, so it is left \
             alone: put the backed-up key in it, or delete it to start with a new key",
            path.display()
        );
    }
    if left_over.is_some() {
        std::fs::remove_file(path).with_context(|| path.display().to_string())?;
    }
    create_key_file(path)
}

/// The key a running server would use, or `None` when no source holds one. Never creates one.
pub fn read_present(
    env_key: Option<&str>,
    key_file: Option<&str>,
    database_path: &str,
) -> anyhow::Result<Option<(DataKey, KeySource)>> {
    let volume_path = key_file_path(database_path);
    let inputs = KeyInputs {
        env_key,
        key_file,
        database_path,
        sealed_rows_exist: false,
        allow_new: false,
    };
    if let Some(found) = explicit_source(&inputs, &volume_path)? {
        return Ok(Some(found));
    }
    let Some(text) =
        key_file_text(&volume_path).with_context(|| volume_path.display().to_string())?
    else {
        return Ok(None);
    };
    let key = parse_key(text.trim()).with_context(|| volume_path.display().to_string())?;
    Ok(Some((key, KeySource::VolumeFile(volume_path))))
}

/// [`read_present`] for the key tools, where no key is an error.
pub fn read_existing(
    env_key: Option<&str>,
    key_file: Option<&str>,
    database_path: &str,
) -> anyhow::Result<(DataKey, KeySource)> {
    read_present(env_key, key_file, database_path)?.with_context(|| {
        format!(
            "no data key: SLIMM_DATA_KEY and SLIMM_DATA_KEY_FILE are unset and {} holds none",
            key_file_path(database_path).display()
        )
    })
}

#[cfg(test)]
mod tests;
