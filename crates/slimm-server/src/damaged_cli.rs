// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `slimm-server open-damaged`: the operator's way to read a copy the seal sweep set aside as
//! damaged (see `media::set_aside`), which is sealed like every other blob.

use std::path::Path;

use anyhow::Context;

use crate::data_key::{DataKey, parse_key, source};
use crate::media::DAMAGED_SUFFIX;
use crate::media::blob_store::open_sealed_file;
use crate::media::sealed_blob::BlobKeys;

/// Writes the bytes of the set-aside copy at `path` to stdout, opened under the key this server
/// would load, or under the one in `key_file` when an earlier key sealed it. Every chunk is checked
/// first, so a wrong key or a damaged file prints nothing.
pub async fn open_damaged(path: &str, key_file: Option<&str>) -> anyhow::Result<()> {
    anyhow::ensure!(
        path.ends_with(DAMAGED_SUFFIX),
        "{path} is not a copy the server set aside: its name does not end in {DAMAGED_SUFFIX}"
    );
    let keys = BlobKeys::derive(&key(key_file).await?);
    let path = path.to_owned();
    tokio::task::spawn_blocking(move || -> anyhow::Result<()> {
        let mut blob =
            open_sealed_file(Path::new(&path), &keys).with_context(|| format!("opening {path}"))?;
        blob.verify()
            .with_context(|| format!("{path} does not open under this key, or is damaged"))?;
        std::io::copy(&mut blob, &mut std::io::stdout().lock())?;
        Ok(())
    })
    .await?
}

async fn key(key_file: Option<&str>) -> anyhow::Result<DataKey> {
    if let Some(file) = key_file {
        let text = tokio::fs::read_to_string(file)
            .await
            .with_context(|| format!("reading {file}"))?;
        return parse_key(text.trim()).with_context(|| file.to_owned());
    }
    let config = crate::config::Config::from_env_with_key()?;
    let (key, _) = source::read_existing(
        config.data_key.as_deref(),
        config.data_key_file.as_deref(),
        &config.database_path,
    )?;
    Ok(key)
}
