// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The operator's tools for an encrypted database: `unseal-database`, `export-database` and
//! `change-data-key`. All of them use the key the server would.

use std::path::PathBuf;

use anyhow::Context;

use crate::config::Config;
use crate::data_key::{parse_key, source};
use crate::db::{key_change, sealing};

/// Turns the encryption off for good, on a stopped server.
pub async fn unseal_database() -> anyhow::Result<()> {
    let config = Config::from_env_with_key()?;
    sealing::unseal(&config).await?;
    println!(
        "ok: {} and the module databases are plain files again",
        config.database_path
    );
    Ok(())
}

/// Writes a plain copy an ordinary SQLite tool can read. Safe beside a running server.
pub async fn export_database(target: &str) -> anyhow::Result<()> {
    let config = Config::from_env_with_key()?;
    sealing::export_plain(&config, PathBuf::from(target)).await?;
    println!("ok: {target} is a plain copy; anyone who has it can read every message");
    Ok(())
}

/// Moves a stopped server to the key in `new_key_file`, past what the old key cannot open if the
/// operator says so.
pub async fn change_data_key(new_key_file: &str, leave_unreadable: bool) -> anyhow::Result<()> {
    let config = Config::from_env_with_key()?;
    let (old, origin) = source::read_existing(
        config.data_key.as_deref(),
        config.data_key_file.as_deref(),
        &config.database_path,
    )?;
    let text = tokio::fs::read_to_string(new_key_file)
        .await
        .with_context(|| format!("reading {new_key_file}"))?;
    let new = parse_key(text.trim()).with_context(|| new_key_file.to_owned())?;
    let left = key_change::change(&config, &old, &new, leave_unreadable).await?;
    if !left.unreadable.is_empty() {
        println!(
            "left as they were, since the old key does not open them: {}. Keep the old key if you hope to \
             get them back",
            left.unreadable.join(", ")
        );
    }
    if left.files > 0 {
        println!(
            "{} media files open with neither key and were left as they are: they are damaged, \
             missing, or were sealed under an even older key",
            left.files
        );
    }
    if left.copies_gone > 0 {
        println!(
            "deleted {} copies made before earlier updates, which only the old key fits; the next \
             update makes a new one",
            left.copies_gone
        );
    }
    println!(
        "ok: the key is changed. Put the new one where the server reads it, {}, before the next \
         start. Its checksum is {}. Backups made before now still need the old key",
        origin.describe(),
        new.checksum()
    );
    Ok(())
}
