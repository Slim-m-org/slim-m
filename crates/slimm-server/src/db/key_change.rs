// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Changing the data key of a stopped server: every database is written anew under a key derived
//! from the new one, and every value sealed in the main one is sealed again.
//!
//! Renaming the new main database into place is the one moment the key changes. The module
//! databases are ready beside theirs by then, and [`finish_module`] puts them in place; a start
//! after a kill does the same, telling by the key which side of that moment the kill was on.
//!
//! The media files follow in small groups (`crate::blob_rekey`), with both keys at hand until the
//! last is done.

use std::path::{Path, PathBuf};

use anyhow::Context;
use sqlx::sqlite::SqliteConnectOptions;

use super::cipher::{self, DatabaseKey, FileState, state_of};
use super::{rewrite, sealing};
use crate::config::Config;
use crate::data_key::DataKey;
use crate::data_key::source::Probe;
use crate::store::Store;

const NEW_SUFFIX: &str = ".newkey";

/// How an operator accepts what cannot be read, said wherever it stops a change.
pub(crate) const GO_ON: &str = "Nothing was changed. Try the key that sealed it, or run this again \
     with --leave-unreadable: it is then left as it is, and lost unless that key turns up";

/// What a change of key left as it was.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Left {
    /// Media files that neither key opened.
    pub files: usize,
    /// Stored values and module databases the old key did not open, as an operator knows them.
    pub unreadable: Vec<String>,
    /// How many copies made before updates were deleted, which only the old key fits.
    pub copies_gone: usize,
}

/// Changes the key `old`, which the server runs on now, to `new`. Finishes an earlier change to
/// the same key that was cut short. What `old` cannot open stops it, unless `leave_unreadable`.
pub async fn change(
    config: &Config,
    old: &DataKey,
    new: &DataKey,
    leave_unreadable: bool,
) -> anyhow::Result<Left> {
    anyhow::ensure!(
        old.to_base64() != new.to_base64(),
        "the new key is the one the server already uses"
    );
    super::second_place::refuse_beside_a_server()?;
    let path = PathBuf::from(&config.database_path);
    let _turn = sealing::turn(&path).await?;
    let sealed = match state_of(&path)? {
        FileState::Missing => anyhow::bail!("there is no database at {}", path.display()),
        state => state == FileState::Sealed,
    };
    let is_done = if sealed {
        rewrite::opens(&path, &DatabaseKey::main(new))
    } else {
        has_changed(&path, old, new).await?
    };
    let mut left = Left::default();
    if !is_done {
        // An earlier change may still need the key before `old` for some files.
        files_after(config, &path, sealed, old).await?;
        let keys = (old, new);
        left = rewrite_databases(config, &path, sealed, keys, leave_unreadable).await?;
    }
    finish_modules(config, new)?;
    left.files = files_after(config, &path, sealed, new).await?;
    Ok(left)
}

/// Seals the media files that are still under the key before `key`, if there are any.
async fn files_after(
    config: &Config,
    path: &Path,
    sealed: bool,
    key: &DataKey,
) -> anyhow::Result<usize> {
    let options = options_for(path);
    let file_key = sealed.then(|| DatabaseKey::main(key));
    let pool = cipher::small_pool(options, file_key).await?;
    let store = Store::new(pool.clone()).with_data_key(key.clone());
    let left = crate::blob_rekey::finish(&store, &config.attachments_dir).await;
    store.close().await;
    pool.close().await;
    left
}

/// Whether a plain database already seals its values with `new`. It cannot tell by itself, and one
/// value that no key opens says nothing.
async fn has_changed(path: &Path, old: &DataKey, new: &DataKey) -> anyhow::Result<bool> {
    let pool = cipher::small_pool(options_for(path), None).await?;
    let store = Store::new(pool.clone());
    let changed = async {
        if store.probe_key_before(new).await? == Probe::Opens {
            return Ok(true);
        }
        Ok(store.opens_any_sealed_value(new).await? && !store.opens_any_sealed_value(old).await?)
    };
    let changed = changed.await;
    store.close().await;
    pool.close().await;
    changed
}

async fn rewrite_databases(
    config: &Config,
    path: &Path,
    sealed: bool,
    (old, new): (&DataKey, &DataKey),
    leave_unreadable: bool,
) -> anyhow::Result<Left> {
    let modules = sealing::module_files(config)?;
    let (path, old, new) = (path.to_owned(), old.clone(), new.clone());
    tokio::task::spawn_blocking(move || {
        let mut left = Left::default();
        for (id, module) in &modules {
            let Err(error) = prepare_module(module, id, &old, &new) else {
                continue;
            };
            // Out of room or in use is no reason to leave a good file behind.
            if rewrite::is_sound(module, Some(&DatabaseKey::module(&old, id))) {
                return Err(error);
            }
            anyhow::ensure!(
                leave_unreadable,
                "the present key does not open the data of the module {id}, or it is damaged: \
                 {error:#}. {GO_ON}"
            );
            left.unreadable.push(format!("the data of the module {id}"));
        }
        let from = sealed.then(|| DatabaseKey::main(&old));
        let to = sealed.then(|| DatabaseKey::main(&new));
        let runtime = tokio::runtime::Handle::current();
        let adjust = |copy: &Path| {
            let keys = (&old, &new);
            let resealed = runtime.block_on(reseal(copy, to.as_ref(), keys, leave_unreadable))?;
            left.unreadable.extend(resealed);
            Ok(())
        };
        // Not after the swap, where a kill would leave copies that no key here opens.
        let last = || left.copies_gone = super::pre_update::remove_all(&path);
        rewrite::in_place_with(&path, from.as_ref(), to.as_ref(), adjust, last)?;
        Ok(left)
    })
    .await?
}

/// Leaves a module's database written under the new key beside the one in use.
fn prepare_module(path: &Path, id: &str, old: &DataKey, new: &DataKey) -> anyhow::Result<()> {
    if state_of(path)? != FileState::Sealed {
        return Ok(());
    }
    let ready = rewrite::with_suffix(path, NEW_SUFFIX);
    remove(&ready)?;
    let (from, to) = (DatabaseKey::module(old, id), DatabaseKey::module(new, id));
    rewrite::copy_stopped(path, Some(&from), &ready, Some(&to))
}

fn options_for(path: &Path) -> SqliteConnectOptions {
    let options = SqliteConnectOptions::new().filename(path);
    match super::second_place::layer_beside(path) {
        Some(layer) => options.vfs(layer),
        None => options,
    }
}

fn finish_modules(config: &Config, key: &DataKey) -> anyhow::Result<()> {
    for (id, path) in sealing::module_files(config)? {
        finish_module(&path, &DatabaseKey::module(key, &id))?;
    }
    Ok(())
}

/// Whether a change of key left a copy of the module database at `path` waiting.
pub(super) fn is_waiting(path: &Path) -> bool {
    let ready = rewrite::with_suffix(path, NEW_SUFFIX);
    ready.exists() || rewrite::with_suffix(&ready, "-journal").exists()
}

/// Puts a module database waiting under `key` in place of one another key encrypted. Beside one
/// that is good as it is, what waits belongs to a change that never happened, perhaps cut off as
/// an empty file, and goes.
pub(super) fn finish_module(path: &Path, key: &DatabaseKey) -> anyhow::Result<()> {
    let ready = rewrite::with_suffix(path, NEW_SUFFIX);
    if !ready.exists() {
        return remove(&ready);
    }
    let sealed = |file: &Path| state_of(file).map(|state| state == FileState::Sealed);
    if !sealed(path)? || rewrite::opens(path, key) {
        return remove(&ready);
    }
    if sealed(&ready)? && rewrite::opens(&ready, key) {
        return rewrite::rename_over(&ready, path);
    }
    tracing::warn!(path = %path.display(), "the data key opens neither this file nor the one waiting for it");
    Ok(())
}

fn remove(copy: &Path) -> anyhow::Result<()> {
    rewrite::remove_copy(copy).with_context(|| format!("removing {}", copy.display()))
}

async fn reseal(
    copy: &Path,
    file_key: Option<&DatabaseKey>,
    (old, new): (&DataKey, &DataKey),
    leave_unreadable: bool,
) -> anyhow::Result<Vec<String>> {
    let options = options_for(copy);
    let pool = cipher::small_pool(options, file_key.cloned()).await?;
    let store = Store::new(pool.clone()).with_data_key(old.clone());
    let done = store.reseal_under(new, leave_unreadable).await;
    store.close().await;
    pool.close().await;
    done
}
