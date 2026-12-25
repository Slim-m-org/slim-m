// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What becomes of the copies when the database gets another key, or its first one: they go.
//!
//! They are not rewritten. The files beside the database are sealed anew with the key, so an older
//! database under it would not fit them, and a copy that is gone can neither be read nor be cut
//! off half rewritten.

use std::path::Path;

use super::folder;
use crate::db::cipher::DatabaseKey;
use crate::db::rewrite;

/// Deletes the copies anybody can read beside a `database` that is encrypted under `key`. Asked at
/// every start, so one that was killed after encrypting it leaves none behind for good.
pub(in crate::db) async fn remove_readable(
    database: &Path,
    key: &DatabaseKey,
) -> anyhow::Result<()> {
    let folder = folder::beside(database);
    if folder::readable(&folder).is_empty() {
        return Ok(());
    }
    // A plain database with a damaged beginning passes for an encrypted one, and these may be all that is left of it.
    if !rewrite::opens(database, key) {
        return Ok(());
    }
    let _turn = folder::take_turn(&folder).await?;
    for path in folder::readable(&folder) {
        folder::remove(&path);
    }
    folder::sync(&folder);
    tracing::warn!(
        folder = %folder.display(),
        "deleted the copies made before earlier updates, because the database is encrypted now and \
         anybody could read them. The way back to an earlier version is a backup until the next \
         update makes a new copy"
    );
    Ok(())
}

/// Deletes every copy beside `database`, whose key is about to change. How many could be gone back to.
pub(in crate::db) fn remove_all(database: &Path) -> usize {
    let folder = folder::beside(database);
    let finished = folder::copies(&folder).len();
    for path in folder::of_copies(&folder) {
        folder::remove(&path);
    }
    folder::sync(&folder);
    finished - folder::copies(&folder).len()
}
