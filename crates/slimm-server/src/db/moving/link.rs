// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One connection through SQLite's own interface, which hands values from one database to another
//! as they are, whatever their type.

use std::ffi::{CStr, CString, c_int};
use std::marker::PhantomData;
use std::path::Path;
use std::ptr;

use anyhow::{Context, ensure};
use libsqlite3_sys as ffi;

use super::super::cipher::{self, DatabaseKey};
use super::super::second_place::PLAIN_LAYER;

const BUSY_MS: c_int = 10_000;

pub(super) struct Link(*mut ffi::sqlite3);

impl Link {
    /// A database that is there already, without the second place. What its schema says is not trusted.
    pub(super) fn beside(path: &Path, key: Option<&DatabaseKey>) -> anyhow::Result<Self> {
        let layer = CString::new(PLAIN_LAYER)?;
        let link = Self::open(path, ffi::SQLITE_OPEN_READWRITE, layer.as_ptr(), key)?;
        link.run("PRAGMA trusted_schema = OFF")?;
        Ok(link)
    }

    /// A database of the server itself, new if it is not there.
    pub(super) fn serving(path: &Path, key: Option<&DatabaseKey>) -> anyhow::Result<Self> {
        let flags = ffi::SQLITE_OPEN_READWRITE | ffi::SQLITE_OPEN_CREATE;
        let link = Self::open(path, flags, ptr::null(), key)?;
        // Whoever moves in deletes the source right after this commit, so it has to be on the disk.
        link.run("PRAGMA journal_mode = WAL; PRAGMA synchronous = FULL")?;
        Ok(link)
    }

    fn open(
        path: &Path,
        flags: c_int,
        layer: *const std::ffi::c_char,
        key: Option<&DatabaseKey>,
    ) -> anyhow::Result<Self> {
        let name = CString::new(path.to_str().context("the path is not UTF-8")?)?;
        let mut db = ptr::null_mut();
        // SAFETY: the names are C strings that outlive the call; `Drop` closes `db` even on error.
        let code = unsafe { ffi::sqlite3_open_v2(name.as_ptr(), &mut db, flags, layer) };
        let link = Self(db);
        ensure!(
            code == ffi::SQLITE_OK,
            "opening {}: {}",
            path.display(),
            cipher::describe(code)
        );
        // SAFETY: `db` is open and used by this thread only.
        unsafe { ffi::sqlite3_busy_timeout(db, BUSY_MS) };
        if let Some(key) = key {
            // SAFETY: as above.
            link.told(unsafe { cipher::set_key(db, key) })?;
        }
        Ok(link)
    }

    pub(super) fn run(&self, sql: &str) -> anyhow::Result<()> {
        let sql = CString::new(sql)?;
        // SAFETY: `db` is open, `sql` lives through the call, and no callback is given.
        let code = unsafe {
            ffi::sqlite3_exec(self.0, sql.as_ptr(), None, ptr::null_mut(), ptr::null_mut())
        };
        self.told(code)
    }

    pub(super) fn prepare(&self, sql: &str) -> anyhow::Result<Statement<'_>> {
        let sql = CString::new(sql)?;
        let mut statement = ptr::null_mut();
        // SAFETY: `db` is open and `sql` lives through the call.
        let code = unsafe {
            ffi::sqlite3_prepare_v2(self.0, sql.as_ptr(), -1, &mut statement, ptr::null_mut())
        };
        self.told(code)?;
        Ok(Statement {
            link: self,
            statement,
            _one_thread: PhantomData,
        })
    }

    /// The first two columns of every row.
    pub(super) fn pairs(&self, sql: &str) -> anyhow::Result<Vec<(String, String)>> {
        let mut statement = self.prepare(sql)?;
        let mut found = Vec::new();
        while statement.step()? {
            found.push((statement.text(0), statement.text(1)));
        }
        Ok(found)
    }

    pub(super) fn text(&self, sql: &str) -> anyhow::Result<String> {
        let mut statement = self.prepare(sql)?;
        ensure!(statement.step()?, "no answer to {sql}");
        Ok(statement.text(0))
    }

    pub(super) fn count(&self, sql: &str) -> anyhow::Result<i64> {
        Ok(self.text(sql)?.parse()?)
    }

    fn told(&self, code: c_int) -> anyhow::Result<()> {
        match code {
            ffi::SQLITE_OK | ffi::SQLITE_ROW | ffi::SQLITE_DONE => Ok(()),
            // SAFETY: `db` is open, and the text is copied before anything else happens to it.
            code => anyhow::bail!("{} ({code})", unsafe {
                CStr::from_ptr(ffi::sqlite3_errmsg(self.0)).to_string_lossy()
            }),
        }
    }
}

impl Drop for Link {
    fn drop(&mut self) {
        // SAFETY: closed once; every statement borrows the link and is finalized before.
        unsafe { ffi::sqlite3_close(self.0) };
    }
}

pub(super) struct Statement<'a> {
    link: &'a Link,
    statement: *mut ffi::sqlite3_stmt,
    _one_thread: PhantomData<*mut ()>,
}

impl Statement<'_> {
    /// Whether there is another row.
    pub(super) fn step(&mut self) -> anyhow::Result<bool> {
        // SAFETY: the statement lives as long as `self`.
        let code = unsafe { ffi::sqlite3_step(self.statement) };
        self.link.told(code)?;
        Ok(code == ffi::SQLITE_ROW)
    }

    fn text(&self, column: c_int) -> String {
        // SAFETY: called on a row; the text is copied before the next step.
        unsafe {
            let text = ffi::sqlite3_column_text(self.statement, column);
            match text.is_null() {
                true => String::new(),
                false => CStr::from_ptr(text.cast()).to_string_lossy().into_owned(),
            }
        }
    }

    /// Runs this insert with the present row of `read`, and says about how many bytes it had.
    pub(super) fn insert_row_of(&mut self, read: &Statement<'_>) -> anyhow::Result<usize> {
        let mut bytes = 0;
        // SAFETY: `read` is on a row, whose values may be bound to another statement; that copies them.
        unsafe {
            for column in 0..ffi::sqlite3_column_count(read.statement) {
                let value = ffi::sqlite3_column_value(read.statement, column);
                let code = ffi::sqlite3_bind_value(self.statement, column + 1, value);
                self.link.told(code)?;
                bytes += match ffi::sqlite3_column_type(read.statement, column) {
                    ffi::SQLITE_TEXT | ffi::SQLITE_BLOB => {
                        ffi::sqlite3_column_bytes(read.statement, column) as usize
                    }
                    _ => 8,
                };
            }
        }
        self.step()?;
        // SAFETY: as for `step`.
        self.link
            .told(unsafe { ffi::sqlite3_reset(self.statement) })?;
        Ok(bytes)
    }
}

impl Drop for Statement<'_> {
    fn drop(&mut self) {
        // SAFETY: finalized once.
        unsafe { ffi::sqlite3_finalize(self.statement) };
    }
}
