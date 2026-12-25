// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Starts that do one thing with the database and end, for whoever updates a server and wants to
//! know before anybody is let in whether the new version gets along with the data.

mod trial;

use std::collections::HashMap;
use std::path::Path;

use anyhow::{Context, bail};
use serde::Serialize;
use sqlx::sqlite::{SqliteConnectOptions, SqliteConnection};
use sqlx::{ConnectOptions, Connection};

use crate::config::Config;
use crate::db;
use crate::db::cipher::{self, DatabaseKey};

/// `SLIMM_MIGRATE`: a start that does not bring an older database up to this version.
const NEVER: &str = "never";

/// Neither starts a server: no address is opened, no sweep runs and nothing is sent anywhere.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum OneTask {
    /// `SLIMM_MIGRATE=only`: bring the database up to this version.
    Migrate,
    /// `SLIMM_CHECK=1`: say whether this version can run on the database as it is.
    Check,
}

impl OneTask {
    pub(crate) fn asked(config: &Config) -> anyhow::Result<Option<Self>> {
        let migrates = match config.migrate.as_deref() {
            None => false,
            Some("only") => true,
            Some(NEVER) => false,
            Some(other) => bail!("SLIMM_MIGRATE can be \"only\" or \"never\", not {other:?}"),
        };
        let checks = config.check.is_some_and(|number| number != 0);
        match (migrates, checks) {
            (true, true) => bail!("SLIMM_MIGRATE and SLIMM_CHECK are two starts, not one"),
            (true, false) => Ok(Some(Self::Migrate)),
            (false, true) => Ok(Some(Self::Check)),
            (false, false) => Ok(None),
        }
    }
}

/// Or a wrong path would make a new, empty database and call it good.
fn database(config: &Config) -> anyhow::Result<&Path> {
    let path = Path::new(&config.database_path);
    if !path.is_file() {
        bail!("there is no database at {}", path.display());
    }
    Ok(path)
}

pub(crate) async fn migrate(config: &Config) -> anyhow::Result<()> {
    database(config)?;
    db::open_for_serving(config).await?.close().await;
    tracing::info!("the database is up to date");
    Ok(())
}

/// With `SLIMM_MIGRATE=never`, refuses a database that would have to be migrated first. One that
/// nobody has registered in is new, or was cut off while it was made, and is finished as always.
pub(crate) async fn refuse_older(
    config: &Config,
    database: &mut SqliteConnection,
) -> anyhow::Result<()> {
    if config.migrate.as_deref() != Some(NEVER) {
        return Ok(());
    }
    let Err(refused) = has_this_schema(database).await else {
        return Ok(());
    };
    let has_people: Result<bool, _> = sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM users)")
        .fetch_one(database)
        .await;
    match has_people {
        Ok(true) => Err(refused),
        _ => Ok(()),
    }
}

/// What a good check prints, on one line.
#[derive(Debug, Serialize)]
struct Checked {
    ok: bool,
    version: &'static str,
    /// The newest migration.
    schema: i64,
    /// Rows, so deleted messages count too.
    messages: i64,
    /// Whether there was an account to try a sign-in with.
    session: bool,
    /// Whether there was a channel to try a message in.
    message: bool,
}

pub(crate) async fn check(config: &Config) -> anyhow::Result<()> {
    let path = database(config)?;
    let key = db::sealing::key_for(config)?;
    let has_second_place = db::second_place::put_in_place_if_set(config)?;
    let mut wal = path.as_os_str().to_owned();
    wal.push("-wal");
    // Without a log beside it nobody has it open, and then not even SQLite's own files are made.
    let is_alone = !Path::new(&wal).exists();
    let mut database = open(path, is_alone, key.as_ref()).await?;
    is_whole(&mut database).await?;
    let schema = has_this_schema(&mut database).await?;
    let messages = count_messages(database).await?;
    // With a second place the log always stays, and whoever starts it knows that nobody else runs.
    if !is_alone && !has_second_place {
        bail!(
            "the database is open or was not closed; end its server, or start once with SLIMM_MIGRATE=only"
        );
    }
    let tried = trial::run(path, key.clone()).await?;
    let after = count_messages(open(path, true, key.as_ref()).await?).await?;
    if after != messages {
        bail!("the check has changed the database: {messages} messages before, {after} after");
    }
    let checked = Checked {
        ok: true,
        version: env!("CARGO_PKG_VERSION"),
        schema,
        messages,
        session: tried.session,
        message: tried.message,
    };
    println!("{}", serde_json::to_string(&checked)?);
    Ok(())
}

/// For reading only.
async fn open(
    path: &Path,
    is_alone: bool,
    key: Option<&DatabaseKey>,
) -> anyhow::Result<SqliteConnection> {
    let options = SqliteConnectOptions::new()
        .filename(path)
        .read_only(true)
        .immutable(is_alone);
    let mut opened = options
        .connect()
        .await
        .context("opening the SQLite database")?;
    if let Some(key) = key {
        cipher::unlock(&mut opened, key).await?;
    }
    Ok(opened)
}

async fn count_messages(mut database: SqliteConnection) -> anyhow::Result<i64> {
    let messages = sqlx::query_scalar("SELECT COUNT(*) FROM messages")
        .fetch_one(&mut database)
        .await
        .context("counting the messages")?;
    database.close().await.context("closing the database")?;
    Ok(messages)
}

async fn is_whole(database: &mut SqliteConnection) -> anyhow::Result<()> {
    let found: Vec<String> = sqlx::query_scalar("PRAGMA quick_check(10)")
        .fetch_all(database)
        .await
        .context("checking the database")?;
    match found.as_slice() {
        [only] if only == "ok" => Ok(()),
        _ => bail!("the database is damaged: {}", found.join("; ")),
    }
}

/// The newest migration, when every one of this version is applied, unchanged, and none it does not
/// know.
pub(crate) async fn has_this_schema(database: &mut SqliteConnection) -> anyhow::Result<i64> {
    let applied: Vec<(i64, bool, Vec<u8>)> =
        sqlx::query_as("SELECT version, success, checksum FROM _sqlx_migrations")
            .fetch_all(database)
            .await
            .context("reading which migrations are applied")?;
    let mut missing = Vec::new();
    let mut applied: HashMap<_, _> = applied
        .into_iter()
        .map(|(version, success, checksum)| (version, (success, checksum)))
        .collect();
    for migration in db::MIGRATIONS.iter() {
        match applied.remove(&migration.version) {
            None => missing.push(migration.version),
            Some((false, _)) => bail!("migration {} was not finished", migration.version),
            Some((true, checksum)) if checksum != *migration.checksum => {
                bail!(
                    "migration {} is not the one this version has",
                    migration.version
                )
            }
            Some(_) => {}
        }
    }
    if let Some(newest) = applied.keys().max() {
        bail!("the database is from a newer version: migration {newest} is not known here");
    }
    if !missing.is_empty() {
        bail!("migrations {missing:?} are not applied; start once with SLIMM_MIGRATE=only");
    }
    let newest = db::MIGRATIONS
        .iter()
        .map(|migration| migration.version)
        .max();
    newest.context("this version has no migrations")
}
