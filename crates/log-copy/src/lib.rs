// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Every commit of a SQLite database in a second place before anybody can read it.
//!
//! `vfs` is SQLite's own file layer with one difference: at the sync of a commit in the write-ahead
//! log it hands the new log bytes to `space` and waits until they are safe. `space` numbers the
//! records and speaks with the copier, `notes` is what lies beside the files, `wal` reads the log's
//! format. `copy` is a small second place for tests. All that is said has the types of `log-core`.

/// `eprintln!` that cannot fail. Standard error may be a file on the very disk that is full, and a panic would end the
/// process for a line that nobody needs.
macro_rules! say {
    ($($what:tt)*) => {{
        use std::io::Write as _;
        let _ = writeln!(std::io::stderr(), $($what)*);
    }};
}

pub mod copy;
pub mod fetch;
pub mod files;
pub mod notes;
pub mod space;
pub mod trace;
pub mod vfs;
pub mod wal;
pub mod wire;
