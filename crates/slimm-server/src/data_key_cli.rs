// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `slimm-server export-data-key` and `slimm-server check-data-key`: the operator's two tools for
//! getting the data key out of the data volume and proving the copy works.

mod verdict;

use std::path::Path;

use anyhow::Context;
use sqlx::SqlitePool;
use sqlx::sqlite::SqliteConnectOptions;

use crate::data_key::source;
use crate::data_key::{DataKey, parse_key};
use crate::db::cipher::{DatabaseKey, FileState, small_pool, state_of};
use crate::store::Pictures;
use verdict::Verdict;

/// Prints the key this server would load, base64 on stdout and its checksum on stderr, so the
/// output can be redirected to a file without the checksum landing in it. Never creates a key.
pub async fn export_data_key() -> anyhow::Result<()> {
    let config = crate::config::Config::from_env_with_key()?;
    let (key, origin) = source::read_existing(
        config.data_key.as_deref(),
        config.data_key_file.as_deref(),
        &config.database_path,
    )?;
    println!("{}", key.to_base64());
    eprintln!("key source: {}", origin.describe());
    eprintln!(
        "checksum: {} (once the key is stored off this server, type it in Space settings, Server health)",
        key.checksum()
    );
    Ok(())
}

/// A WAL file this long or shorter holds no frame, only its header.
const WAL_HEADER_BYTES: u64 = 32;

/// What `check-data-key` reads. `media_dir` holds `avatars/`; without it no picture is tried.
pub struct KeyCheck<'a> {
    pub db: &'a str,
    pub key_file: &'a str,
    pub media_dir: Option<&'a str>,
}

/// Succeeds when the server's start gate would admit the key for the database, and says what it
/// still cannot open. The database is opened read-only and is never changed; rows its WAL still
/// holds are read too, so the answer is the one the gate would give.
pub async fn check_data_key(check: KeyCheck<'_>) -> anyhow::Result<()> {
    let KeyCheck {
        db,
        key_file,
        media_dir,
    } = check;
    let text = tokio::fs::read_to_string(key_file)
        .await
        .with_context(|| format!("reading {key_file}"))?;
    let key: DataKey = parse_key(text.trim()).with_context(|| key_file.to_owned())?;
    let in_wal = wal_has_frames(Path::new(db));
    let options = SqliteConnectOptions::new()
        .filename(Path::new(db))
        .read_only(true)
        .immutable(!in_wal);
    let encrypted = state_of(Path::new(db))? == FileState::Sealed;
    let file_key = encrypted.then(|| DatabaseKey::main(&key));
    let pool = small_pool(options, file_key)
        .await
        .with_context(|| format!("opening {db}"))?;
    if encrypted && !readable(&pool).await {
        anyhow::bail!(
            "the key in {key_file} does not open the sealed rows in {db}: the database itself is \
             encrypted under another key, or damaged"
        );
    }
    let store = crate::store::Store::new(pool.clone()).with_data_key(key.clone());
    let read = async {
        let standing = store.data_key_standing().await?;
        let pictures = crate::store::try_sealed_pictures(
            &pool,
            media_dir
                .map(|dir| Path::new(dir).join("avatars"))
                .as_deref(),
            &key,
        )
        .await?;
        anyhow::Ok((standing, pictures))
    };
    let (standing, pictures) = read.await.with_context(|| match in_wal {
        true => format!(
            "reading {db} with the changes {db}-wal holds, which in a read-only directory \
             also needs {db}-shm; copy the database and its -wal to a writable directory and \
             check that copy"
        ),
        false => format!("reading {db}"),
    })?;
    let untried = untried_reason(media_dir, pictures);
    match verdict::judge(&standing, pictures) {
        Verdict::NothingSealed if encrypted => {
            println!("ok: the key opens the encrypted database {db}");
        }
        Verdict::NothingSealed => {
            println!("ok: {db} holds no sealed rows, so there is nothing the key must open");
        }
        Verdict::Admitted {
            allowed_earlier,
            unopened,
        } => {
            println!("{}", admitted(db, allowed_earlier, &unopened));
            if let Some(reason) = untried {
                println!(
                    "the sealed profile pictures ({}) were not tried: {reason}",
                    pictures.sealed
                );
            }
        }
        Verdict::Refused { unopened } => anyhow::bail!(
            "the key in {key_file} does not open the sealed rows in {db}: not the {}",
            unopened.join(", ")
        ),
        Verdict::Untried => anyhow::bail!(
            "the only sealed data in {db} are profile pictures ({}) and none was tried, so the \
             key could not be checked: {}",
            pictures.sealed,
            untried.unwrap_or_default()
        ),
    }
    Ok(())
}

async fn readable(pool: &SqlitePool) -> bool {
    let tables = sqlx::query("SELECT count(*) FROM sqlite_schema");
    tables.fetch_one(pool).await.is_ok()
}

fn admitted(db: &str, allowed_earlier: bool, unopened: &[String]) -> String {
    let unopened = unopened.join(", ");
    match (allowed_earlier, unopened.is_empty()) {
        (_, true) => format!("ok: the key opens the sealed rows in {db}"),
        (true, false) => format!(
            "ok: SLIMM_DATA_KEY_ALLOW_NEW allowed this key on an earlier start, so the server \
             starts on it, but it cannot open the {unopened} in {db}"
        ),
        (false, false) => format!(
            "ok: the key opens the sealed rows in {db}, but not the {unopened}, which another \
             key sealed"
        ),
    }
}

/// Why no recorded sealed picture was tried, when there are some and none was.
fn untried_reason(media_dir: Option<&str>, pictures: Pictures) -> Option<String> {
    if pictures.sealed == 0 || pictures.opened + pictures.failed > 0 {
        return None;
    }
    Some(match media_dir {
        None => "pass --media-dir with the media directory, which holds avatars/, to try them"
            .to_owned(),
        Some(dir) => format!("{dir}/avatars holds none of them as recorded"),
    })
}

/// Whether `db`'s WAL holds changes, which only SQLite's WAL index reads, as the server's own
/// connections do. Without any the file is the whole database, read as immutable: that needs no
/// WAL index, so a read-only mount of a stopped server's volume or a backup works too.
fn wal_has_frames(db: &Path) -> bool {
    let mut wal = db.as_os_str().to_owned();
    wal.push("-wal");
    std::fs::metadata(wal).is_ok_and(|wal| wal.len() > WAL_HEADER_BYTES)
}
