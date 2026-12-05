// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `slimm-server export-data-key` and `slimm-server check-data-key`: the operator's two tools for
//! getting the data key out of the data volume and proving the copy works.

use std::path::Path;

use anyhow::Context;
use sqlx::sqlite::SqliteConnectOptions;

use crate::data_key::source::{self, Probe};
use crate::data_key::{DataKey, parse_key};

/// Prints the key this server would load, base64 on stdout and its checksum on stderr, so the
/// output can be redirected to a file without the checksum landing in it. Never creates a key.
pub async fn export_data_key() -> anyhow::Result<()> {
    let config = crate::config::Config::from_env()?;
    let (key, origin) = source::read_existing(
        config.data_key.as_deref(),
        config.data_key_file.as_deref(),
        &config.database_path,
    )?;
    println!("{}", key.to_base64());
    eprintln!("key source: {}", origin.describe());
    eprintln!(
        "checksum: {} (type it into Settings once the key is stored off this server)",
        key.checksum()
    );
    Ok(())
}

/// A WAL file this long or shorter holds no frame, only its header.
const WAL_HEADER_BYTES: u64 = 32;

/// Succeeds when the key in `key_file` opens every sealed row of the database at `db`, or when
/// the database holds none. The database is opened read-only and is never changed; rows its WAL
/// still holds are read too, so the answer is the one the server's start gate would give.
pub async fn check_data_key(db: &str, key_file: &str) -> anyhow::Result<()> {
    let text = tokio::fs::read_to_string(key_file)
        .await
        .with_context(|| format!("reading {key_file}"))?;
    let key: DataKey = parse_key(text.trim()).with_context(|| key_file.to_owned())?;
    let in_wal = wal_has_frames(Path::new(db));
    let options = SqliteConnectOptions::new()
        .filename(Path::new(db))
        .read_only(true)
        .immutable(!in_wal);
    let pool = sqlx::SqlitePool::connect_with(options)
        .await
        .with_context(|| format!("opening {db}"))?;
    let store = crate::store::Store::new(pool);
    let probe = store
        .probe_sealed_rows(&key)
        .await
        .with_context(|| match in_wal {
            true => format!(
                "reading {db} with the changes {db}-wal holds, which in a read-only directory \
             also needs {db}-shm; copy the database and its -wal to a writable directory and \
             check that copy"
            ),
            false => format!("reading {db}"),
        })?;
    match probe {
        Probe::Opens => {
            println!("ok: the key opens the sealed rows in {db}");
            Ok(())
        }
        Probe::NoRows => {
            println!("ok: {db} holds no sealed rows, so there is nothing the key must open");
            Ok(())
        }
        Probe::Fails => {
            anyhow::bail!("the key in {key_file} does not open the sealed rows in {db}")
        }
    }
}

/// Whether `db`'s WAL holds changes, which only SQLite's WAL index reads, as the server's own
/// connections do. Without any the file is the whole database, read as immutable: that needs no
/// WAL index, so a read-only mount of a stopped server's volume or a backup works too.
fn wal_has_frames(db: &Path) -> bool {
    let mut wal = db.as_os_str().to_owned();
    wal.push("-wal");
    std::fs::metadata(wal).is_ok_and(|wal| wal.len() > WAL_HEADER_BYTES)
}
