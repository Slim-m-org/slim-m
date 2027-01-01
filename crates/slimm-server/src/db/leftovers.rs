// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Plain copies of a database lying beside the encrypted one, where they give everything away.

use std::collections::HashSet;
use std::fs::Metadata;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

use super::cipher::{FileState, state_of};
use super::pre_update;
use crate::arrange::Arrange as _;

/// What SQLite puts beside a database, each with pages or parts of its index in it.
const BESIDE: [&str; 3] = ["-wal", "-shm", "-journal"];

/// The databases in the data folder and in `modules` that anybody can read and the server does not
/// use: moved aside by a restore, exported, or copied there by hand. With them whatever can be read
/// of the copies made before updates, of which nothing is ever in use.
pub(crate) fn plain_copies(database: &Path, modules: &Path) -> Vec<PathBuf> {
    let folder = database.parent().filter(|dir| !dir.as_os_str().is_empty());
    let folder = folder.unwrap_or(Path::new("."));
    let mut files = files_in(folder);
    files.extend(files_in(modules));
    let is_used = |path: &Path| is_used(path, database, folder, modules);
    let inode = |meta: &Metadata| (meta.dev(), meta.ino());
    let used: HashSet<_> = files
        .iter()
        .filter(|(path, _)| is_used(path))
        .map(|(_, meta)| inode(meta))
        .collect();
    let mut found: Vec<_> = files
        .into_iter()
        // By inode too: reading a second name of an open database would drop SQLite's locks on it.
        .filter(|(path, meta)| !is_used(path) && !used.contains(&inode(meta)))
        .filter(|(path, _)| state_of(path).is_ok_and(|state| state == FileState::Plain))
        .map(|(path, _)| path)
        .collect();
    let copies = files_in(&folder.join(pre_update::FOLDER)).into_iter();
    let copies = copies.filter(|(_, meta)| !used.contains(&inode(meta)));
    found.extend(
        copies
            .map(|(path, _)| path)
            .filter(|path| is_readable(path)),
    );
    found.arrange();
    found
}

/// Whether anybody can read this file of a database nobody has open. A log or journal begins the
/// same beside either kind, so the database it belongs to is asked.
pub(super) fn is_readable(path: &Path) -> bool {
    let name = path.to_string_lossy();
    let database = BESIDE.iter().find_map(|end| name.strip_suffix(end));
    let state = state_of(Path::new(database.unwrap_or(&name))).ok();
    match database {
        Some(_) => state != Some(FileState::Sealed),
        None => state == Some(FileState::Plain),
    }
}

/// The server's own database, and those of its modules.
fn is_used(path: &Path, database: &Path, folder: &Path, modules: &Path) -> bool {
    let name = path.file_name();
    if path.parent() == Some(folder) && name == database.file_name() {
        return true;
    }
    let id = name
        .and_then(std::ffi::OsStr::to_str)
        .and_then(|name| name.strip_suffix(".db"));
    path.parent() == Some(modules) && id.is_some_and(crate::module_runtime::valid_file_id)
}

fn files_in(folder: &Path) -> Vec<(PathBuf, Metadata)> {
    let Ok(entries) = std::fs::read_dir(folder) else {
        return Vec::new();
    };
    let file = |entry: std::fs::DirEntry| {
        let path = entry.path();
        let meta = std::fs::metadata(&path).ok()?;
        meta.is_file().then_some((path, meta))
    };
    entries.flatten().filter_map(file).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn whatever_can_be_read_of_a_copy_before_an_update_is_found() {
        let dir = std::env::temp_dir().join(format!("slimm-leftovers-{}", uuid::Uuid::now_v7()));
        let folder = dir.join(pre_update::FOLDER);
        std::fs::create_dir_all(&folder).unwrap();
        let (plain, sealed, log) = (b"SQLite format 3\0 and more", [0x91; 64], [0x37; 64]);
        let put = |name: &str, bytes: &[u8]| std::fs::write(folder.join(name), bytes).unwrap();
        std::fs::write(dir.join("slimm.db"), sealed).unwrap();
        put("encrypted.db", &sealed);
        put("encrypted.db-wal", &log);
        put("skipped", b"no room");
        let readable = [
            "half.db.partial",
            "half.db.partial-wal",
            "looked-into.db",
            "looked-into.db-journal",
            "looked-into.db-shm",
            "looked-into.db-wal",
            "orphan.db-journal",
        ];
        for name in readable {
            let is_beside = BESIDE.iter().any(|end| name.ends_with(end));
            put(name, if is_beside { &log } else { plain });
        }

        let found = plain_copies(&dir.join("slimm.db"), &dir.join("modules"));

        std::fs::remove_dir_all(&dir).unwrap();
        assert_eq!(found, readable.map(|name| folder.join(name)));
    }
}
