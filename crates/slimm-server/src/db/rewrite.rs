// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Writing a database file anew under another key, or under none.
//!
//! The new file is built beside the old one, synced, checked, and only then renamed over it. Until
//! the rename the old file is untouched and complete, so a kill at any point leaves one good
//! database under the usual name. The old file has no `-wal` by then, so none is left to be
//! replayed into the new one.

use std::ffi::{CStr, CString, c_int};
use std::fs::{File, TryLockError};
use std::path::{Path, PathBuf};
use std::ptr;

use anyhow::Context;
use libsqlite3_sys as ffi;
use zeroize::{Zeroize, Zeroizing};

use super::cipher::{self, DatabaseKey, FileState};

/// Room left over beside the copy itself.
const SPARE_BYTES: u64 = 32 * 1024 * 1024;
const BUSY_MS: c_int = 5000;

/// The unfinished copy of `path`, which only this module writes and may always delete.
pub(super) fn staging_path(path: &Path) -> PathBuf {
    with_suffix(path, ".rewriting")
}

pub(super) fn with_suffix(path: &Path, suffix: &str) -> PathBuf {
    let mut name = path.as_os_str().to_owned();
    name.push(suffix);
    name.into()
}

/// The turn to rewrite files in the folder of `path`, waited for and held until this is dropped.
/// Another start would otherwise remove a copy that is still being written, or rewrite the file
/// that was just replaced. `None` when there is no such folder yet.
pub(super) fn take_turn(path: &Path) -> std::io::Result<Option<File>> {
    let folder = match File::open(folder_of(path)) {
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        opened => opened?,
    };
    match folder.try_lock() {
        Err(TryLockError::WouldBlock) => {
            tracing::info!("waiting for another process that rewrites the database");
            folder.lock()?;
        }
        Err(TryLockError::Error(error)) => return Err(error),
        Ok(()) => {}
    }
    Ok(Some(folder))
}

/// Removes what a killed rewrite of `path` left behind.
pub(super) fn clear_staging(path: &Path) -> std::io::Result<()> {
    remove_copy(&staging_path(path))
}

/// Removes an unfinished copy and its journal, if there is one.
pub(super) fn remove_copy(copy: &Path) -> std::io::Result<()> {
    for file in [with_suffix(copy, "-journal"), copy.to_owned()] {
        match std::fs::remove_file(&file) {
            Err(error) if error.kind() != std::io::ErrorKind::NotFound => return Err(error),
            _ => {}
        }
    }
    Ok(())
}

/// Rewrites the database at `path` from the key `from` to the key `to`, in place. Blocking.
///
/// Refuses while any other process or connection has the database open.
pub(super) fn in_place(
    path: &Path,
    from: Option<&DatabaseKey>,
    to: Option<&DatabaseKey>,
) -> anyhow::Result<()> {
    in_place_with(path, from, to, |_| Ok(()), || {})
}

/// [`in_place`], with `adjust` changing the copy before it is checked, and `last` once it is good and
/// on the disk, right before it takes the old one's place.
pub(super) fn in_place_with(
    path: &Path,
    from: Option<&DatabaseKey>,
    to: Option<&DatabaseKey>,
    adjust: impl FnOnce(&Path) -> anyhow::Result<()>,
    last: impl FnOnce(),
) -> anyhow::Result<()> {
    let old = Source::open_alone(path, from)?;
    let staging = staging_path(path);
    clear_staging(path).with_context(|| format!("removing {}", staging.display()))?;
    let written = create_private(&staging)
        .and_then(|()| old.copy_into(&staging, to))
        .and_then(|()| adjust(&staging))
        .and_then(|()| share_like(path, &staging))
        .and_then(|()| finish(path, &staging, to));
    if written.is_err() {
        let _ = clear_staging(path);
    }
    written?;
    last();
    rename_over(&staging, path)
}

/// Puts the finished `new` file where `path` is, for good.
pub(super) fn rename_over(new: &Path, path: &Path) -> anyhow::Result<()> {
    std::fs::rename(new, path)
        .with_context(|| format!("putting the new {} in place", path.display()))?;
    sync_folder(path)
}

/// Whether `key` opens the encrypted database at `path`, which stays as it is: closing it would
/// otherwise fold its log in, behind the back of a second place.
pub(super) fn opens(path: &Path, key: &DatabaseKey) -> bool {
    Source::open(path, Some(key)).is_ok_and(|source| source.keep_the_log())
}

/// Whether the database at `path` can be read from its first page to its last.
pub(super) fn is_sound(path: &Path, key: Option<&DatabaseKey>) -> bool {
    let check = |source: Source| source.text("PRAGMA old.quick_check(1)");
    Source::open(path, key)
        .and_then(check)
        .is_ok_and(|said| said == "ok")
}

/// Writes a copy of the database at `path` to `target`, beside a server that is running.
pub(super) fn copy_live(
    path: &Path,
    from: Option<&DatabaseKey>,
    target: &Path,
    to: Option<&DatabaseKey>,
) -> anyhow::Result<()> {
    copy(Source::open(path, from)?, target, to)
}

/// As [`copy_live`], refusing while anyone else has the database open, and leaving no `-wal`.
pub(super) fn copy_stopped(
    path: &Path,
    from: Option<&DatabaseKey>,
    target: &Path,
    to: Option<&DatabaseKey>,
) -> anyhow::Result<()> {
    copy(Source::open_alone(path, from)?, target, to)
}

/// Runs `statements` on the database at `path`, attached as `old`, and a new plain one at
/// `target`, attached as `facts`.
pub(super) fn write_facts(
    path: &Path,
    key: Option<&DatabaseKey>,
    target: &Path,
    statements: &[&str],
) -> anyhow::Result<()> {
    Source::open(path, key)?.write_facts(target, statements)
}

fn copy(source: Source, target: &Path, to: Option<&DatabaseKey>) -> anyhow::Result<()> {
    create_private(target)?;
    let shared = || match to {
        Some(_) => share_like(&source.path, target),
        // Everything can be read in a plain copy, so it stays its owner's alone.
        None => Ok(()),
    };
    let written = source
        .copy_into(target, to)
        .and_then(|()| shared())
        .and_then(|()| finish(&source.path, target, to));
    if written.is_err() {
        let _ = remove_copy(target);
    }
    written
}

/// The empty file a copy is written into, which nobody else can read while it is.
fn create_private(copy: &Path) -> anyhow::Result<()> {
    use std::os::unix::fs::OpenOptionsExt;
    let mut options = std::fs::OpenOptions::new();
    let created = options.write(true).create_new(true).mode(0o600).open(copy);
    created
        .map(drop)
        .with_context(|| format!("creating {}", copy.display()))
}

fn share_like(path: &Path, copy: &Path) -> anyhow::Result<()> {
    Ok(std::fs::set_permissions(
        copy,
        std::fs::metadata(path)?.permissions(),
    )?)
}

/// Gets the copy onto the disk and proves that it is what was asked for: encrypted or plain by its own first bytes, readable with the key, and sound.
fn finish(path: &Path, copy: &Path, to: Option<&DatabaseKey>) -> anyhow::Result<()> {
    File::open(copy)?.sync_all()?;
    let wanted = match to {
        Some(_) => FileState::Sealed,
        None => FileState::Plain,
    };
    anyhow::ensure!(
        cipher::state_of(copy)? == wanted,
        "the copy of {} is not {wanted:?} by its first bytes",
        path.display()
    );
    let check = Source::open(copy, to)?.text("PRAGMA old.quick_check(1)")?;
    anyhow::ensure!(
        check == "ok",
        "the copy of {} is damaged: {check}",
        path.display()
    );
    Ok(())
}

fn sync_folder(path: &Path) -> anyhow::Result<()> {
    File::open(folder_of(path))?.sync_all()?;
    Ok(())
}

fn folder_of(path: &Path) -> &Path {
    let folder = path.parent().filter(|dir| !dir.as_os_str().is_empty());
    folder.unwrap_or(Path::new("."))
}

/// Refuses when the volume has no room for a second copy of the database.
pub(super) fn ensure_room(path: &Path) -> anyhow::Result<()> {
    let size = |path: &Path| std::fs::metadata(path).map_or(0, |meta| meta.len());
    let needed = size(path) + size(&with_suffix(path, "-wal")) + SPARE_BYTES;
    let free = crate::capacity::host::disk_bytes(folder_of(path));
    if let Some((free, _)) = free {
        anyhow::ensure!(
            free >= needed,
            "{} needs {} MiB free beside it to be rewritten and there are {}. It was not changed",
            path.display(),
            needed.div_ceil(1024 * 1024),
            free / (1024 * 1024)
        );
    }
    Ok(())
}

/// The database to copy, attached as `old` to an empty connection: a copy takes the key of the
/// connection's main database when none is named, so a plain copy needs a main without one.
struct Source {
    db: *mut ffi::sqlite3,
    path: PathBuf,
}

impl Source {
    fn open(path: &Path, key: Option<&DatabaseKey>) -> anyhow::Result<Self> {
        let mut db = ptr::null_mut();
        let flags = ffi::SQLITE_OPEN_READWRITE | ffi::SQLITE_OPEN_CREATE | ffi::SQLITE_OPEN_URI;
        // SAFETY: the name is a C string and `db` outlives the call; `Drop` closes it even on error.
        let code =
            unsafe { ffi::sqlite3_open_v2(c":memory:".as_ptr(), &mut db, flags, ptr::null()) };
        let source = Self {
            db,
            path: path.to_owned(),
        };
        anyhow::ensure!(
            code == ffi::SQLITE_OK,
            "opening SQLite: {}",
            cipher::describe(code)
        );
        // SAFETY: `db` is open and used by this thread only.
        unsafe { ffi::sqlite3_busy_timeout(db, BUSY_MS) };
        let old = uri(path, &[("mode", "rw")], key)?;
        let attach = Zeroizing::new(format!("ATTACH {} AS old", old.as_str()));
        source.run(&attach)?;
        source
            .text("SELECT count(*) FROM old.sqlite_schema")
            .with_context(|| super::sealing::unreadable(path, key.is_some()))?;
        Ok(source)
    }

    /// As [`Self::open`], and nobody else can have the file open or change it until this is dropped.
    fn open_alone(path: &Path, key: Option<&DatabaseKey>) -> anyhow::Result<Self> {
        ensure_room(path)?;
        let source = Self::open(path, key)?;
        // Leaving WAL mode needs the file to oneself and folds the -wal in.
        let mode = source
            .text("PRAGMA old.journal_mode = DELETE")
            .with_context(|| {
                format!(
                    "{} is open in another process; stop the server and every slimm-server \
                     command first",
                    path.display()
                )
            })?;
        anyhow::ensure!(mode == "delete", "{} stayed in {mode} mode", path.display());
        source.run("PRAGMA old.locking_mode = EXCLUSIVE")?;
        source.run("BEGIN; SELECT count(*) FROM old.sqlite_schema; COMMIT")?;
        Ok(source)
    }

    fn keep_the_log(&self) -> bool {
        let (on, unasked) = (1 as c_int, ptr::null_mut::<c_int>());
        // SAFETY: `db` is open, and this setting takes an int and a pointer that may be null.
        let code = unsafe {
            ffi::sqlite3_db_config(self.db, ffi::SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE, on, unasked)
        };
        code == ffi::SQLITE_OK
    }

    fn copy_into(&self, target: &Path, key: Option<&DatabaseKey>) -> anyhow::Result<()> {
        // An encrypted page keeps 32 bytes for itself, which a plain copy would otherwise inherit.
        let plain: &[_] = if key.is_none() {
            &[("reserve", "0")]
        } else {
            &[]
        };
        let new = uri(target, plain, key)?;
        self.run(&Zeroizing::new(format!("VACUUM old INTO {}", new.as_str())))
            .with_context(|| format!("writing {}", target.display()))
    }

    /// Runs `statements` with the empty plain database at `target` attached as `facts`.
    fn write_facts(&self, target: &Path, statements: &[&str]) -> anyhow::Result<()> {
        let target = uri(target, &[("mode", "rwc")], None)?;
        self.run(&format!("ATTACH {} AS facts; BEGIN", target.as_str()))?;
        for statement in statements {
            self.run(statement)?;
        }
        self.run("COMMIT; DETACH facts")
    }

    fn run(&self, sql: &str) -> anyhow::Result<()> {
        let sql = Zeroizing::new(CString::new(sql)?);
        // SAFETY: `db` is open, `sql` lives through the call, and no callback is given.
        let code = unsafe {
            ffi::sqlite3_exec(
                self.db,
                sql.as_ptr(),
                None,
                ptr::null_mut(),
                ptr::null_mut(),
            )
        };
        self.told(code)
    }

    /// The first column of the first row.
    fn text(&self, sql: &str) -> anyhow::Result<String> {
        let sql = Zeroizing::new(CString::new(sql)?);
        let mut statement = ptr::null_mut();
        // SAFETY: `db` and `sql` outlive the calls, and the text is copied before the statement ends.
        unsafe {
            let code =
                ffi::sqlite3_prepare_v2(self.db, sql.as_ptr(), -1, &mut statement, ptr::null_mut());
            self.told(code)?;
            let step = ffi::sqlite3_step(statement);
            let text = (step == ffi::SQLITE_ROW).then(|| ffi::sqlite3_column_text(statement, 0));
            let text = text
                .filter(|text| !text.is_null())
                .map(|text| CStr::from_ptr(text.cast()).to_string_lossy().into_owned());
            ffi::sqlite3_finalize(statement);
            match text {
                Some(text) => Ok(text),
                None => {
                    self.told(step)?;
                    anyhow::bail!("{} gave no answer", self.path.display())
                }
            }
        }
    }

    /// Only the code's own words: SQLite's message would quote the statement's file name and key.
    fn told(&self, code: c_int) -> anyhow::Result<()> {
        let name = self.path.display();
        match code {
            ffi::SQLITE_OK | ffi::SQLITE_ROW | ffi::SQLITE_DONE => Ok(()),
            ffi::SQLITE_FULL => anyhow::bail!("the disk is full; {name} was not changed"),
            code => anyhow::bail!("{name}: {}", cipher::describe(code)),
        }
    }
}

impl Drop for Source {
    fn drop(&mut self) {
        // SAFETY: the connection is closed once, and every statement was finalized.
        unsafe { ffi::sqlite3_close(self.db) };
    }
}

/// `path` as a quoted SQLite URI. An empty key would still leave the choice to the engine, so a
/// plain file is named by leaving the key out.
fn uri(
    path: &Path,
    query: &[(&str, &str)],
    key: Option<&DatabaseKey>,
) -> anyhow::Result<Zeroizing<String>> {
    let path = path
        .to_str()
        .with_context(|| format!("{} is not UTF-8", path.display()))?;
    let encoded: String = path
        .bytes()
        .map(|byte| match byte {
            b'/' | b'.' | b'-' | b'_' => char::from(byte).to_string(),
            byte if byte.is_ascii_alphanumeric() => char::from(byte).to_string(),
            byte => format!("%{byte:02X}"),
        })
        .collect();
    let named = |(name, value): &(&str, &str)| format!("{name}={value}");
    let mut query: Vec<String> = query.iter().map(named).collect();
    let layer = super::second_place::layer_beside(Path::new(path));
    query.extend(layer.map(|layer| format!("vfs={layer}")));
    let key = key.map(DatabaseKey::raw_form);
    query.extend(key.iter().map(|key| format!("key={}", key.as_str())));
    let joined = Zeroizing::new(query.join("&"));
    query.zeroize();
    Ok(Zeroizing::new(format!(
        "'file:{encoded}?{}'",
        joined.as_str()
    )))
}
