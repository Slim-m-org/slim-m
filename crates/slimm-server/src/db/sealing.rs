// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whether the database files are encrypted, and turning that on once.
//!
//! The file itself says what it is. `SLIMM_DATABASE_SEALING` only asks for a new database to start
//! encrypted and for a plain one to be converted; turning it off never decrypts anything, which
//! only `slimm-server unseal-database` does.

use std::path::{Path, PathBuf};

use anyhow::{Context, bail};
use sqlx::sqlite::SqliteSynchronous;

use super::cipher::{DatabaseKey, FileState, state_of};
use super::rewrite;
use crate::config::Config;
use crate::data_key::source::{KeySource, read_present};
use crate::data_key::{DataKey, KEY_FILE_NAME};
use crate::store::Store;

/// Why a database could not be read, as far as the engine can tell.
pub(super) fn unreadable(path: &Path, keyed: bool) -> String {
    let path = path.display();
    if keyed {
        format!("the data key does not open {path}, or the file is damaged. Nothing was changed")
    } else {
        format!("{path} could not be read")
    }
}

/// The data key a running server would use for `config`, never creating one.
fn present_key(config: &Config) -> anyhow::Result<Option<(DataKey, KeySource)>> {
    read_present(
        config.data_key.as_deref(),
        config.data_key_file.as_deref(),
        &config.database_path,
    )
}

/// The key the database file needs, or `None` for a plain one. A missing key is a refusal: an
/// encrypted database is never replaced by an empty one, nor a new one quietly started plain.
pub(crate) fn key_for(config: &Config) -> anyhow::Result<Option<DatabaseKey>> {
    let path = Path::new(&config.database_path);
    match state_of(path).with_context(|| format!("reading {}", path.display()))? {
        FileState::Plain => Ok(None),
        FileState::Sealed => Ok(Some(DatabaseKey::main(&required_key(config)?))),
        FileState::Missing if config.database_sealing => {
            Ok(Some(DatabaseKey::main(&key_kept_elsewhere(config)?)))
        }
        FileState::Missing => Ok(None),
    }
}

fn required_key(config: &Config) -> anyhow::Result<DataKey> {
    let found = present_key(config)?;
    let (key, source) = found.with_context(|| {
        format!(
            "{} is encrypted (or not a database) and there is no data key: neither \
             SLIMM_DATA_KEY_FILE nor SLIMM_DATA_KEY_FD gives one and there is no \
             {KEY_FILE_NAME} beside it. Without the key nothing in it can be read",
            config.database_path
        )
    })?;
    refuse_the_environment(config, &source)?;
    if let Some(path) = others_can_read(&source) {
        tracing::warn!(
            path = %path.display(),
            "other users of this machine can read the data key; make it 0600"
        );
    }
    Ok(key)
}

/// An environment is shown by `docker inspect` and `/proc` and inherited by every child, so a
/// key that opens every message does not come that way.
fn refuse_the_environment(config: &Config, source: &KeySource) -> anyhow::Result<()> {
    anyhow::ensure!(
        *source != KeySource::Environment || config.data_key_fd.is_some(),
        "the key of an encrypted database cannot come from SLIMM_DATA_KEY, because an environment \
         is easy to read for others. Put the same key into a file only the server can read (0600), \
         outside the data volume, and name it in SLIMM_DATA_KEY_FILE. Nothing was changed"
    );
    Ok(())
}

fn others_can_read(source: &KeySource) -> Option<&Path> {
    use std::os::unix::fs::PermissionsExt;
    let (KeySource::File(path) | KeySource::VolumeFile(path)) = source else {
        return None;
    };
    let mode = std::fs::metadata(path).ok()?.permissions().mode();
    (mode & 0o077 != 0).then_some(path)
}

/// The data key, which must not lie in the folder it is to protect.
fn key_kept_elsewhere(config: &Config) -> anyhow::Result<DataKey> {
    match present_key(config)? {
        Some((key, source)) if source.outside_volume() => {
            refuse_the_environment(config, &source)?;
            if let Some(path) = others_can_read(&source) {
                bail!(
                    "other users of this machine can read the data key in {}; make it 0600, owned \
                     by the user the server runs as. Nothing was changed",
                    path.display()
                );
            }
            Ok(key)
        }
        _ => bail!(
            "SLIMM_DATABASE_SEALING is on, but the data key is not kept outside the data volume, \
             so whoever copies the volume could read the database anyway. Move the key out first \
             (docs/OPERATING.md, The data key) and give it as SLIMM_DATA_KEY_FILE \
             or SLIMM_DATA_KEY_FD. Nothing was changed"
        ),
    }
}

/// The database of a server that starts, with its files brought to what `config` asks for.
pub struct Settled {
    pub pool: sqlx::SqlitePool,
    pub encrypted: bool,
    /// The modules whose data cannot be used, by id.
    pub modules_off: Vec<String>,
}

pub async fn open_settled(config: &Config) -> anyhow::Result<Settled> {
    let modules_off = settle(config).await?;
    let pool = super::open_for_serving(config).await?;
    Ok(Settled {
        encrypted: super::cipher::is_encrypted(&pool).await?,
        pool,
        modules_off,
    })
}

/// Brings the files to what `config` asks for, before the server opens any of them: finishes a
/// change of key, converts a plain database, and then the module databases beside it.
/// Answers the modules whose database cannot be used, which no other part of the server waits for.
pub async fn settle(config: &Config) -> anyhow::Result<Vec<String>> {
    let path = PathBuf::from(&config.database_path);
    let _turn = match state_of(&path)? {
        FileState::Plain if !config.database_sealing && !rewrite::staging_path(&path).exists() => {
            return Ok(Vec::new());
        }
        _ => turn(&path).await?,
    };
    rewrite::clear_staging(&path)
        .with_context(|| format!("removing an unfinished copy of {}", path.display()))?;
    if state_of(&path)? == FileState::Plain && config.database_sealing {
        super::second_place::refuse_beside_a_server().context(
            "a database with a second place starts encrypted, or is encrypted before it gets one",
        )?;
        let key = key_kept_elsewhere(config)?;
        admit(config, &key).await?;
        let started = std::time::Instant::now();
        rewritten(path.clone(), None, Some(DatabaseKey::main(&key))).await?;
        tracing::info!(
            elapsed_ms = started.elapsed().as_millis(),
            "the database is encrypted now"
        );
    }
    if state_of(&path)? == FileState::Sealed {
        let key = required_key(config)?;
        super::pre_update::remove_readable(&path, &DatabaseKey::main(&key)).await?;
        return settle_modules(config, &path, &key).await;
    }
    Ok(Vec::new())
}

/// See [`rewrite::take_turn`].
pub(super) async fn turn(path: &Path) -> anyhow::Result<Option<std::fs::File>> {
    let path = path.to_owned();
    let taken = tokio::task::spawn_blocking(move || rewrite::take_turn(&path)).await?;
    taken.context("locking the data directory")
}

/// Refuses a key the start gate would refuse, before the database is locked under it.
async fn admit(config: &Config, key: &DataKey) -> anyhow::Result<()> {
    let pool = super::connect_with_key(config, None, SqliteSynchronous::Full).await?;
    let store = Store::new(pool.clone()).with_data_key(key.clone());
    let admitted = store.admit_data_key_for_tool().await;
    store.close().await;
    pool.close().await;
    admitted
}

/// Encrypts every module database that is still plain, as a restore or a killed start leaves it.
async fn settle_modules(
    config: &Config,
    main: &Path,
    key: &DataKey,
) -> anyhow::Result<Vec<String>> {
    let mut unsettled = Vec::new();
    for (id, path) in module_files(config)? {
        rewrite::clear_staging(&path)?;
        if super::key_change::is_waiting(&path) || state_of(&path)? == FileState::Plain {
            unsettled.push((id, path));
        }
    }
    // The key of a change that was cut off before the main file must not take the modules with it.
    anyhow::ensure!(
        unsettled.is_empty() || rewrite::opens(main, &DatabaseKey::main(key)),
        unreadable(main, true)
    );
    let mut off = Vec::new();
    for (id, path) in unsettled {
        if let Err(error) = settle_module(&path, &DatabaseKey::module(key, &id)).await {
            tracing::error!(
                module = id,
                path = %path.display(),
                error = format!("{error:#}"),
                "this module's data is damaged or could not be encrypted; the file is left as it \
                 is and the module cannot use its data until it is repaired, restored or deleted"
            );
            off.push(id);
        }
    }
    Ok(off)
}

async fn settle_module(path: &Path, key: &DatabaseKey) -> anyhow::Result<()> {
    super::key_change::finish_module(path, key)?;
    if state_of(path)? == FileState::Plain {
        rewritten(path.to_owned(), None, Some(key.clone())).await?;
    }
    Ok(())
}

/// Every module database by its module's id.
pub(super) fn module_files(config: &Config) -> anyhow::Result<Vec<(String, PathBuf)>> {
    let dir = match &config.modules_dir {
        Some(dir) => PathBuf::from(dir),
        None => Path::new(&config.database_path).with_file_name("modules"),
    };
    let entries = match std::fs::read_dir(&dir) {
        Ok(entries) => entries,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(error) => return Err(error).with_context(|| format!("reading {}", dir.display())),
    };
    let mut found = Vec::new();
    for entry in entries {
        let name = entry?.file_name();
        let id = name.to_str().and_then(|name| name.strip_suffix(".db"));
        if let Some(id) = id.filter(|id| crate::module_runtime::valid_file_id(id)) {
            found.push((id.to_owned(), dir.join(&name)));
        }
    }
    Ok(found)
}

pub(super) async fn rewritten(
    path: PathBuf,
    from: Option<DatabaseKey>,
    to: Option<DatabaseKey>,
) -> anyhow::Result<()> {
    tokio::task::spawn_blocking(move || rewrite::in_place(&path, from.as_ref(), to.as_ref()))
        .await?
}

/// Decrypts the database and every module database: the way back, for a server that is stopped.
pub async fn unseal(config: &Config) -> anyhow::Result<()> {
    anyhow::ensure!(
        !config.database_sealing,
        "SLIMM_DATABASE_SEALING is still on, so the next start would encrypt the database again; \
         turn it off first"
    );
    super::second_place::refuse_beside_a_server()?;
    let path = PathBuf::from(&config.database_path);
    let _turn = turn(&path).await?;
    let key = required_key(config)?;
    // The main file last: while it is encrypted, a start takes plain module files back in.
    for (id, module) in module_files(config)? {
        if state_of(&module)? == FileState::Sealed {
            rewritten(module, Some(DatabaseKey::module(&key, &id)), None).await?;
        }
    }
    if state_of(&path)? == FileState::Sealed {
        rewritten(path, Some(DatabaseKey::main(&key)), None).await?;
    }
    Ok(())
}

/// Writes a plain copy of the encrypted database to `target`, beside a running server.
pub async fn export_plain(config: &Config, target: PathBuf) -> anyhow::Result<()> {
    let path = PathBuf::from(&config.database_path);
    let key = key_for(config)?;
    tokio::task::spawn_blocking(move || rewrite::copy_live(&path, key.as_ref(), &target, None))
        .await?
}
