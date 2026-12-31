// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Snapshots of an encrypted database for the backup container, which has no key by design.
//!
//! The container writes `snapshot-request` ("main <id>" or "modules <id>") into its status
//! directory. The server answers in `sealed-snapshot/<id>/` beside the database: the copies,
//! encrypted under the same keys, and beside the main one a small plain file of facts, which is
//! what the backup, the drill and the restore must know to copy and check the media files.
//! `done.json` is written last. The answer goes when the request does.

use std::path::{Path, PathBuf};
use std::time::Duration;

use anyhow::Context;
use sha2::{Digest, Sha256};

use super::cipher::DatabaseKey;
use super::{rewrite, sealing};
use crate::config::Config;
use crate::data_key::DataKey;

const REQUEST: &str = "snapshot-request";
const FOLDER: &str = "sealed-snapshot";
const POLL: Duration = Duration::from_secs(2);

/// What the facts say. No message, name, address or setting: media file names and digests, which
/// the backup's own media folder shows as well, the ids those belong to, module ids and versions.
const FACTS: &[&str] = &[
    "CREATE TABLE facts._sqlx_migrations AS SELECT version, success FROM old._sqlx_migrations",
    "CREATE TABLE facts.attachments AS SELECT sha256, size, original_size, full_size, \
     small_sha256 FROM old.attachments",
    "CREATE TABLE facts.sealed_blobs AS SELECT * FROM old.sealed_blobs",
    "CREATE TABLE facts.lost_sealed_blobs AS SELECT * FROM old.lost_sealed_blobs",
    "CREATE TABLE facts.profile_files AS SELECT * FROM old.profile_files",
    "CREATE TABLE facts.users AS SELECT id, 'not shown' AS username, avatar_updated_at, \
     banner_updated_at, call_tile_picture_updated_at, deleted_at FROM old.users \
     WHERE avatar_updated_at IS NOT NULL OR banner_updated_at IS NOT NULL \
     OR call_tile_picture_updated_at IS NOT NULL",
    "CREATE TABLE facts.space_settings AS SELECT id, banner_updated_at, icon_updated_at \
     FROM old.space_settings",
    "CREATE TABLE facts.linked_accounts AS SELECT provider, user_id, avatar_updated_at \
     FROM old.linked_accounts WHERE avatar_updated_at IS NOT NULL",
    "CREATE TABLE facts.discord_post_pictures AS SELECT id FROM old.discord_post_pictures",
    "CREATE TABLE facts.installed_modules AS SELECT id, \
     iif(coalesce(data_schema, 'null') = 'null', 'null', '{}') AS data_schema, \
     approved_host_capabilities FROM old.installed_modules",
];

/// Answers the backup container's requests for as long as the server runs, when its database is
/// `encrypted`.
pub fn spawn(config: &Config, key: DataKey, encrypted: bool) {
    let database = PathBuf::from(&config.database_path);
    let folder = database.with_file_name(FOLDER);
    let _ = std::fs::remove_dir_all(&folder);
    let Some(status) = config.backup_status_dir.as_deref().map(PathBuf::from) else {
        return;
    };
    if !encrypted {
        return;
    }
    let config = config.clone();
    crate::blocking::detached(async move {
        let mut answered = None;
        let mut poll = tokio::time::interval(POLL);
        loop {
            poll.tick().await;
            let asked = Request::read(&status.join(REQUEST)).await;
            if asked == answered {
                continue;
            }
            if answered.is_some() {
                let _ = tokio::fs::remove_dir_all(&folder).await;
            }
            if let Some(request) = &asked {
                answer(&config, &key, request, &folder).await;
            }
            answered = asked;
        }
    });
}

#[derive(Clone, PartialEq, Eq)]
struct Request {
    modules: bool,
    id: String,
}

impl Request {
    async fn read(path: &Path) -> Option<Self> {
        let text = tokio::fs::read_to_string(path).await.ok()?;
        let (what, id) = text.trim().split_once(' ')?;
        let plain = |byte: u8| byte.is_ascii_alphanumeric() || byte == b'-';
        let named = !id.is_empty() && id.len() <= 64 && id.bytes().all(plain);
        (named && matches!(what, "main" | "modules")).then(|| Self {
            modules: what == "modules",
            id: id.to_owned(),
        })
    }
}

async fn answer(config: &Config, key: &DataKey, request: &Request, folder: &Path) {
    let into = folder.join(&request.id);
    let work = (config.clone(), key.clone(), request.modules, into.clone());
    let made = crate::blocking::blocking(move || {
        let (config, key, modules, into) = work;
        take(&config, &key, modules, &into)
    })
    .await
    .unwrap_or_else(|error| Err(error.into()));
    let error = made.err().map(|error| format!("{error:#}"));
    if let Some(error) = &error {
        tracing::warn!(error, "could not take the snapshot the backup asked for");
    }
    let done = serde_json::json!({ "error": error }).to_string();
    if let Err(error) = place(&into.join("done.json"), done.as_bytes()) {
        tracing::warn!(%error, "could not answer the backup's request for a snapshot");
    }
}

/// Whole under its name or not there, since the other side polls for it.
fn place(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    if let Some(folder) = path.parent() {
        std::fs::create_dir_all(folder)?;
    }
    let partial = path.with_extension("partial");
    std::fs::write(&partial, bytes)?;
    std::fs::rename(&partial, path)
}

/// Writes the asked-for copies into the new folder `into`.
pub fn take(config: &Config, key: &DataKey, modules: bool, into: &Path) -> anyhow::Result<()> {
    std::fs::create_dir_all(into).with_context(|| format!("creating {}", into.display()))?;
    if !modules {
        let database = Path::new(&config.database_path);
        return snapshot_main(database, &DatabaseKey::main(key), &into.join("slimm.db"));
    }
    for (id, path) in sealing::module_files(config)? {
        if std::fs::metadata(&path)?.len() == 0 {
            continue;
        }
        let file_key = DatabaseKey::module(key, &id);
        let copy = into.join(format!("{id}.db"));
        // One damaged file must not cost the backup of the others.
        if let Err(error) = snapshot_module(&path, &file_key, &copy) {
            tracing::warn!(
                module = id,
                error = format!("{error:#}"),
                "no snapshot of its data"
            );
            std::fs::write(rewrite::with_suffix(&copy, ".error"), format!("{error:#}"))?;
        }
    }
    Ok(())
}

fn snapshot_module(path: &Path, key: &DatabaseKey, copy: &Path) -> anyhow::Result<()> {
    rewrite::ensure_room(path)?;
    rewrite::copy_live(path, Some(key), copy, Some(key))?;
    let (digest, _) = digest_of(copy)?;
    Ok(std::fs::write(
        rewrite::with_suffix(copy, ".sha256"),
        digest,
    )?)
}

fn snapshot_main(database: &Path, key: &DatabaseKey, copy: &Path) -> anyhow::Result<()> {
    rewrite::ensure_room(database)?;
    rewrite::copy_live(database, Some(key), copy, Some(key))?;
    let (digest, size) = digest_of(copy)?;
    let recorded = format!(
        "CREATE TABLE facts.sealed_snapshot AS SELECT '{digest}' AS sha256, {size} AS size"
    );
    let mut statements = FACTS.to_vec();
    statements.push(&recorded);
    // From the copy, so that the facts are of the same moment.
    rewrite::write_facts(
        copy,
        Some(key),
        &rewrite::with_suffix(copy, ".facts"),
        &statements,
    )
}

fn digest_of(path: &Path) -> anyhow::Result<(String, u64)> {
    let mut hasher = Sha256::new();
    let size = std::io::copy(&mut std::fs::File::open(path)?, &mut hasher)?;
    Ok((crate::media::to_hex(&hasher.finalize()), size))
}
