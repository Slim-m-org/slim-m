// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Plain copies of a database lying beside the encrypted one, where they give everything away.

use std::collections::HashSet;
use std::fs::Metadata;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

use super::cipher::{FileState, state_of};

/// The databases in the data folder and in `modules` that anybody can read and the server does not
/// use: moved aside by a restore, exported, or copied there by hand.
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
    found.sort();
    found
}

/// The server's own database, and those of its modules.
fn is_used(path: &Path, database: &Path, folder: &Path, modules: &Path) -> bool {
    let name = path.file_name();
    if path.parent() == Some(folder) && name == database.file_name() {
        return true;
    }
    let id = name
        .and_then(|name| name.to_str())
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
