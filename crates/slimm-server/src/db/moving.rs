// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The databases of a Space that moves: copies of them when it leaves, and their rows, table by
//! table, when it arrives.
//!
//! A database that arrives was made by a stranger. It is opened beside the server's own one, and
//! only values go from it into tables that this version made itself, so no trigger, view or odd
//! table in it is ever part of the Space. They go in commits of a few MiB, because with a second
//! place each commit is in memory once, and waits for the other host however small it is.

use std::path::{Path, PathBuf};

use anyhow::{Context, bail, ensure};
use sqlx::sqlite::SqliteConnectOptions;
use sqlx::{Executor, SqlitePool};

use super::cipher::{self, DatabaseKey, small_pool};
use super::second_place::PLAIN_LAYER;
use super::{rewrite, sealing};
use crate::config::Config;
use crate::data_key::DataKey;

mod link;

use link::Link;

/// Rows go over until a commit has about so much.
const COMMIT_BYTES: usize = 4 * 1024 * 1024;
/// What a deleted row counts for in that.
const DELETED_ROW: usize = 200;
/// Of this version, or facts about where the Space was: the target keeps its own.
const NOT_TAKEN: [&str; 3] = ["_sqlx_migrations", "second_files", "data_exports"];

/// Rows that name a file with more than letters, digits, dots, dashes and underscores in it.
const NAMES_ELSEWHERE: &str = "WITH named (name) AS (
     SELECT stored_name FROM sealed_blobs UNION ALL SELECT stored_name FROM lost_sealed_blobs
     UNION ALL SELECT name FROM profile_files UNION ALL SELECT stored_name FROM profile_files)
     SELECT count(*) FROM named WHERE name = '' OR name GLOB '.*' OR name GLOB '*[^A-Za-z0-9._-]*'";

pub(crate) struct Copies {
    /// By id.
    pub(crate) modules: Vec<String>,
    /// What could not be read.
    pub(crate) left_out: Vec<String>,
}

/// Writes `slimm.db` and `modules/<id>.db` into `folder`, as they are now and under the same key.
pub(crate) fn copies(
    config: &Config,
    key: Option<&DataKey>,
    folder: &Path,
) -> anyhow::Result<Copies> {
    let main = Path::new(&config.database_path);
    let main_key = key.map(DatabaseKey::main);
    rewrite::ensure_room(main)?;
    let target = folder.join("slimm.db");
    rewrite::copy_live(main, main_key.as_ref(), &target, main_key.as_ref())?;
    let (mut modules, mut left_out) = (Vec::new(), Vec::new());
    for (id, path) in sealing::module_files(config)? {
        if std::fs::metadata(&path)?.len() == 0 {
            continue;
        }
        rewrite::ensure_room(&path)?;
        let key = key.map(|key| DatabaseKey::module(key, &id));
        let copy = folder.join("modules").join(format!("{id}.db"));
        match rewrite::copy_live(&path, key.as_ref(), &copy, key.as_ref()) {
            Ok(()) => modules.push(id),
            // Out of room is no reason to leave good data behind.
            Err(error) if rewrite::is_sound(&path, key.as_ref()) => return Err(error),
            Err(error) => {
                tracing::error!(
                    module = id,
                    error = format!("{error:#}"),
                    "its data is damaged and stays behind"
                );
                left_out.push(format!("the data of the module {id}, which is damaged"));
            }
        }
    }
    Ok(Copies { modules, left_out })
}

fn beside(path: &Path) -> SqliteConnectOptions {
    SqliteConnectOptions::new().filename(path).vfs(PLAIN_LAYER)
}

/// Opens the database that arrived at `path` for the first time: its log is folded in, it is read
/// from end to end, and what it does not know yet of this version's schema is added.
pub(crate) async fn admit(path: &Path, key: Option<&DataKey>) -> anyhow::Result<()> {
    let file_key = if_sealed(path, key.map(DatabaseKey::main))?;
    let opened = small_pool(beside(path), file_key).await;
    let pool = opened.context("the data key does not fit this database")?;
    let done = admitted(&pool).await;
    pool.close().await;
    done
}

async fn admitted(pool: &SqlitePool) -> anyhow::Result<()> {
    // Nothing a crafted schema calls may do more than SQLite's harmless functions do.
    pool.execute("PRAGMA trusted_schema = OFF; PRAGMA cell_size_check = ON")
        .await?;
    let looked = sqlx::query("SELECT count(*) FROM sqlite_schema");
    looked
        .fetch_one(pool)
        .await
        .context("the data key does not fit this database, or it is no database")?;
    pool.execute("PRAGMA journal_mode = DELETE").await?;
    let checked: String = sqlx::query_scalar("PRAGMA quick_check(1)")
        .fetch_one(pool)
        .await?;
    ensure!(checked == "ok", "the database is damaged: {checked}");
    let known: Option<i64> = sqlx::query_scalar("SELECT max(version) FROM _sqlx_migrations")
        .fetch_one(pool)
        .await
        .context("this is not the database of a Space")?;
    let newest = super::MIGRATIONS.iter().map(|it| it.version).max();
    ensure!(
        known <= newest,
        "the Space was run by a newer version than there is here"
    );
    let known = known.context("this is not the database of a Space")?;
    own_programs(pool, known).await?;
    super::MIGRATIONS
        .run(pool)
        .await
        .context("bringing the database up to this version")?;
    let mut one = pool.acquire().await?;
    crate::one_task::has_this_schema(&mut one).await?;
    Ok(())
}

/// Puts the triggers and views of our own migrations up to `version` in place of all that came, so
/// that nothing a stranger wrote runs while the later migrations and a new key change rows.
async fn own_programs(arrived: &SqlitePool, version: i64) -> anyhow::Result<()> {
    let ours = small_pool(beside(Path::new(":memory:")), None).await?;
    super::MIGRATIONS.run_to(version, &ours).await?;
    let came: Vec<(String, String)> = sqlx::query_as(
        "SELECT type, name FROM sqlite_schema WHERE type IN ('trigger', 'view') ORDER BY type",
    )
    .fetch_all(arrived)
    .await?;
    let made: Vec<String> = sqlx::query_scalar(
        "SELECT sql FROM sqlite_schema WHERE type IN ('trigger', 'view') ORDER BY type DESC, rowid",
    )
    .fetch_all(&ours)
    .await?;
    ours.close().await;
    let mut change = arrived.begin().await?;
    for (kind, name) in came {
        let sql = format!("DROP {kind} IF EXISTS {}", quoted(&name));
        let drop = sqlx::raw_sql(sqlx::AssertSqlSafe(sql));
        drop.execute(&mut *change).await?;
    }
    for sql in made {
        let make = sqlx::raw_sql(sqlx::AssertSqlSafe(sql));
        let made = make.execute(&mut *change).await;
        made.context("the tables are not those of its version")?;
    }
    Ok(change.commit().await?)
}

/// The key for the file at `path`, which this process does not have open, if it needs one.
fn if_sealed(path: &Path, key: Option<DatabaseKey>) -> anyhow::Result<Option<DatabaseKey>> {
    let is_sealed = cipher::state_of(path)? == cipher::FileState::Sealed;
    ensure!(
        !is_sealed || key.is_some(),
        "the database is encrypted, and its data key is not given"
    );
    Ok(key.filter(|_| is_sealed))
}

/// Copies the rows of the database at `from` into a new one at `to`, which proves that all of them
/// fit into the tables of this version before anything here is replaced.
///
/// `from` is under `key` or plain, and `to` is encrypted if the server's own database is.
pub(crate) async fn rehearse(
    from: &Path,
    to: &Path,
    key: &DataKey,
    is_encrypted: bool,
) -> anyhow::Result<()> {
    rewrite::remove_copy(to)?;
    let options = beside(to).create_if_missing(true);
    let key = DatabaseKey::main(key);
    let new_key = is_encrypted.then(|| key.clone());
    let pool = small_pool(options, new_key.clone()).await?;
    pool.execute("PRAGMA journal_mode = DELETE; PRAGMA synchronous = OFF")
        .await?;
    let made = super::MIGRATIONS.run(&pool).await;
    pool.close().await;
    made?;
    let old_key = if_sealed(from, Some(key))?;
    let (from, to) = (from.to_owned(), to.to_owned());
    tokio::task::spawn_blocking(move || {
        let old = Link::beside(&from, old_key.as_ref())?;
        let new = Link::beside(&to, new_key.as_ref())?;
        new.run("PRAGMA synchronous = OFF")?;
        replace_rows(&old, &new, &new)?;
        let check = new.text("PRAGMA quick_check(1)")?;
        ensure!(check == "ok", "the copied database is damaged: {check}");
        let elsewhere = new.count(NAMES_ELSEWHERE)?;
        ensure!(
            elsewhere == 0,
            "a stored file in the database has a name that leads elsewhere"
        );
        let orphans = new.count("SELECT count(*) FROM pragma_foreign_key_check")?;
        if orphans > 0 {
            tracing::warn!(
                orphans,
                "rows that name something missing came along as they were"
            );
        }
        // One more commit, whose sync brings everything before it to the disk too.
        new.run("PRAGMA synchronous = FULL")?;
        new.run("PRAGMA user_version = 0")
    })
    .await?
}

/// Puts the rows of the rehearsed database at `from` in place of those of the server's own. Cut
/// off, it is begun again from the start. Blocking; nothing else may use the database.
pub(crate) fn take_over(config: &Config, from: &Path, key: Option<&DataKey>) -> anyhow::Result<()> {
    let key = key.map(DatabaseKey::main);
    let old = Link::beside(from, key.as_ref())?;
    let new = Link::serving(Path::new(&config.database_path), key.as_ref())?;
    replace_rows(&old, &new, &old)
}

/// `made` is a database of this version whose triggers are whole.
fn replace_rows(old: &Link, new: &Link, made: &Link) -> anyhow::Result<()> {
    let triggers = made.pairs("SELECT name, sql FROM sqlite_schema WHERE type = 'trigger'")?;
    ensure!(
        !triggers.is_empty(),
        "the copy to take from has no triggers"
    );
    new.run("PRAGMA foreign_keys = OFF")?;
    let mut commits = Commits::begin(new)?;
    // They would write a second time what the tables they write to bring along.
    for (name, _) in new.pairs("SELECT name, '' FROM sqlite_schema WHERE type = 'trigger'")? {
        new.run(&format!("DROP TRIGGER {}", quoted(&name)))?;
    }
    let tables = tables(new)?;
    for table in &tables {
        new.run(&format!("DELETE FROM {}", quoted(table)))?;
        let rows = usize::try_from(new.count("SELECT changes()")?)?;
        commits.wrote(rows.saturating_mul(DELETED_ROW))?;
    }
    for table in &tables {
        copy_table(old, &mut commits, table).with_context(|| format!("the rows of {table}"))?;
    }
    for (_, sql) in &triggers {
        new.run(sql)?;
    }
    commits.end()
}

/// What is written to a database, cut into commits of about [`COMMIT_BYTES`] wherever that falls.
struct Commits<'a> {
    to: &'a Link,
    bytes: usize,
}

impl<'a> Commits<'a> {
    fn begin(to: &'a Link) -> anyhow::Result<Self> {
        to.run("BEGIN IMMEDIATE")?;
        Ok(Self { to, bytes: 0 })
    }

    fn wrote(&mut self, bytes: usize) -> anyhow::Result<()> {
        self.bytes = self.bytes.saturating_add(bytes);
        if self.bytes >= COMMIT_BYTES {
            self.to.run("COMMIT")?;
            self.to.run("BEGIN IMMEDIATE")?;
            self.bytes = 0;
        }
        Ok(())
    }

    fn end(self) -> anyhow::Result<()> {
        self.to.run("COMMIT")
    }
}

/// Every table that holds rows itself: those behind a search index count, the index does not.
fn tables(of: &Link) -> anyhow::Result<Vec<String>> {
    let found = of.pairs(
        "SELECT name, '' FROM sqlite_schema WHERE type = 'table' AND rootpage > 0
         AND (name NOT LIKE 'sqlite\\_%' ESCAPE '\\' OR name = 'sqlite_sequence')",
    )?;
    let names = found.into_iter().map(|(name, _)| name);
    Ok(names
        .filter(|name| !NOT_TAKEN.contains(&name.as_str()))
        .collect())
}

fn copy_table(old: &Link, commits: &mut Commits<'_>, table: &str) -> anyhow::Result<()> {
    let new = commits.to;
    let named = quoted(table);
    let columns = new.pairs(&format!(
        "SELECT name, '' FROM pragma_table_xinfo({}) WHERE hidden = 0",
        text(table)
    ))?;
    let is_real = old.count(&format!(
        "SELECT count(*) FROM sqlite_schema WHERE type = 'table' AND rootpage > 0 AND name = {}",
        text(table)
    ))?;
    ensure!(is_real == 1, "it is missing in the database that arrived");
    let mut names: Vec<_> = columns.iter().map(|(name, _)| quoted(name)).collect();
    let has_rowid = new.count(&format!(
        "SELECT count(*) FROM pragma_table_list WHERE schema = 'main' AND wr = 0 AND name = {}",
        text(table)
    ))? == 1;
    if has_rowid
        && !columns
            .iter()
            .any(|(name, _)| name.eq_ignore_ascii_case("rowid"))
    {
        // A search index names its rows by it.
        names.push("rowid".to_owned());
    }
    let list = names.join(", ");
    let marks = vec!["?"; names.len()].join(", ");
    let order = if has_rowid { " ORDER BY rowid" } else { "" };
    let mut read = old.prepare(&format!("SELECT {list} FROM {named}{order}"))?;
    let mut write = new.prepare(&format!("INSERT INTO {named} ({list}) VALUES ({marks})"))?;
    while read.step()? {
        commits.wrote(write.insert_row_of(&read)?)?;
    }
    Ok(())
}

/// Every module database in `folder`, by its module's id.
pub(crate) fn arrived_modules(folder: &Path) -> anyhow::Result<Vec<(String, PathBuf)>> {
    let mut found = Vec::new();
    for entry in std::fs::read_dir(folder)? {
        let name = entry?.file_name();
        let id = name.to_str().and_then(|name| name.strip_suffix(".db"));
        if let Some(id) = id.filter(|id| crate::module_runtime::valid_file_id(id)) {
            found.push((id.to_owned(), folder.join(&name)));
        }
    }
    Ok(found)
}

/// Looks at one module database as [`admit`] does at the main one.
pub(crate) async fn admit_module(
    path: &Path,
    id: &str,
    key: Option<&DataKey>,
) -> anyhow::Result<()> {
    let file_key = if_sealed(path, key.map(|key| DatabaseKey::module(key, id)))?;
    let pool = small_pool(beside(path), file_key).await?;
    let done = async {
        pool.execute("PRAGMA trusted_schema = OFF; PRAGMA cell_size_check = ON")
            .await?;
        pool.execute("PRAGMA journal_mode = DELETE").await?;
        let checked: String = sqlx::query_scalar("PRAGMA quick_check(1)")
            .fetch_one(&pool)
            .await?;
        ensure!(checked == "ok", "it is damaged: {checked}");
        anyhow::Ok(())
    };
    let done = done.await;
    pool.close().await;
    done.with_context(|| format!("the data of the module {id}"))
}

/// Puts the module databases in `folder` in place of those here. Blocking; no module may run.
pub(crate) fn take_modules(
    config: &Config,
    folder: &Path,
    key: &DataKey,
    is_encrypted: bool,
) -> anyhow::Result<()> {
    let here = match &config.modules_dir {
        Some(dir) => PathBuf::from(dir),
        None => Path::new(&config.database_path).with_file_name("modules"),
    };
    for (_, path) in sealing::module_files(config)? {
        remove(&path)?;
    }
    std::fs::create_dir_all(&here)?;
    for (id, from) in arrived_modules(folder)? {
        let key = DatabaseKey::module(key, &id);
        let old = Link::beside(&from, if_sealed(&from, Some(key.clone()))?.as_ref())?;
        let new_key = is_encrypted.then_some(&key);
        let new = Link::serving(&here.join(format!("{id}.db")), new_key)?;
        copy_module(&old, &new).with_context(|| format!("the data of the module {id}"))?;
    }
    Ok(())
}

fn remove(path: &Path) -> anyhow::Result<()> {
    if super::second_place::is_set() {
        log_copy::vfs::gone(path)?;
    }
    for end in ["-wal", "-shm", ""] {
        match std::fs::remove_file(rewrite::with_suffix(path, end)) {
            Err(error) if error.kind() != std::io::ErrorKind::NotFound => return Err(error.into()),
            _ => {}
        }
    }
    Ok(())
}

/// A module makes its own tables, so here the statements that make them come along.
fn copy_module(old: &Link, new: &Link) -> anyhow::Result<()> {
    let made = |kinds: &str| {
        old.pairs(&format!(
            "SELECT name, sql FROM sqlite_schema WHERE sql IS NOT NULL AND type IN ({kinds})
             AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\' ORDER BY rowid"
        ))
    };
    if old.count("SELECT count(*) FROM sqlite_schema WHERE type = 'table' AND rootpage = 0")? > 0 {
        bail!("it has a kind of table that no module may have");
    }
    new.run("PRAGMA foreign_keys = OFF")?;
    let mut commits = Commits::begin(new)?;
    for (_, sql) in made("'table'")? {
        new.run(&sql)?;
    }
    for table in tables(new)? {
        copy_table(old, &mut commits, &table)?;
    }
    for (_, sql) in made("'index', 'view', 'trigger'")? {
        new.run(&sql)?;
    }
    commits.end()
}

fn quoted(name: &str) -> String {
    format!("\"{}\"", name.replace('"', "\"\""))
}

fn text(value: &str) -> String {
    format!("'{}'", value.replace('\'', "''"))
}

/// A plain database can still have values that are sealed under a data key.
pub(crate) async fn refuse_sealed_values(path: &Path) -> anyhow::Result<()> {
    let pool = small_pool(beside(path), None).await?;
    let store = crate::store::Store::new(pool.clone());
    let sealed = store.has_sealed_secrets().await;
    store.close().await;
    pool.close().await;
    ensure!(
        !sealed?,
        "some of what is in it is sealed, so its data key is needed too"
    );
    Ok(())
}

/// The database that [`rehearse`] made, to go on with it. Each commit is on the disk when it is back.
pub(crate) async fn open_ready(path: &Path, key: &DataKey) -> anyhow::Result<SqlitePool> {
    let key = if_sealed(path, Some(DatabaseKey::main(key)))?;
    Ok(small_pool(beside(path), key).await?)
}

/// How many people, messages and files on messages the database at `path` has, for its owner to compare.
pub(crate) async fn counted(path: &Path, key: &DataKey) -> anyhow::Result<(i64, i64, i64)> {
    let pool = open_ready(path, key).await?;
    let store = crate::store::Store::new(pool.clone());
    let counted = async {
        anyhow::Ok((
            store.people_who_joined().await?,
            store.messages_kept().await?,
            store.files_on_messages().await?,
        ))
    };
    let counted = counted.await;
    store.close().await;
    pool.close().await;
    counted
}

pub(crate) fn forget(copy: &Path) -> anyhow::Result<()> {
    Ok(rewrite::remove_copy(copy)?)
}

#[cfg(test)]
mod tests;
