// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the server does while its disk is full, or its own share of it is used up: it answers that
//! nothing can be saved now, and everything that is there can still be read.
//!
//! It begins to refuse a little before the last byte, so that deleting something, which has to
//! write as well, still works then.

use std::io::ErrorKind;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock, PoisonError};
use std::time::{Duration, Instant};

use sqlx::error::DatabaseError;

use crate::capacity::host::{Free, free};

/// Kept for deletions, and for what the server writes by itself.
const RESERVE_BYTES: u64 = 16 * 1024 * 1024;
const RESERVE_FILES: u64 = 32;
/// Once it refuses it waits for this many times the reserve, or it would go back and forth.
const ENOUGH: u64 = 2;
const LOOK_EVERY: Duration = Duration::from_secs(1);

/// `SQLITE_FULL`, `SQLITE_IOERR_WRITE` as for a used up quota, and `SQLITE_IOERR_SHMSIZE`.
const FULL: [&str; 3] = ["13", "778", "4874"];

static WATCHED: OnceLock<Watched> = OnceLock::new();

struct Watched {
    dir: PathBuf,
    last: Mutex<Option<(Instant, bool)>>,
}

/// From now on [`refuses`] looks at the disk with this database.
pub(crate) fn watch(database: &Path) {
    let folder = database.parent().filter(|it| !it.as_os_str().is_empty());
    let dir = folder.unwrap_or(Path::new(".")).to_owned();
    let last = Mutex::default();
    let _ = WATCHED.set(Watched { dir, last });
}

/// Whether something new may not be written now. Looks at most once a second, and only when asked.
pub(crate) fn refuses() -> bool {
    WATCHED.get().is_some_and(|watched| {
        let mut last = watched.last.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some((at, was)) = *last
            && at.elapsed() < LOOK_EVERY
        {
            return was;
        }
        let was = last.is_some_and(|(_, was)| was);
        let is = free(&watched.dir).is_some_and(|free| is_too_little(free, was));
        *last = Some((Instant::now(), is));
        drop(last);
        match (was, is) {
            (false, true) => tracing::error!("the disk is full, nothing new is saved"),
            (true, false) => tracing::info!("there is room on the disk again"),
            _ => {}
        }
        is
    })
}

fn is_too_little(free: Free, refused: bool) -> bool {
    let times = if refused { ENOUGH } else { 1 };
    let few = |files| files < RESERVE_FILES * times;
    free.bytes < RESERVE_BYTES * times || free.files.is_some_and(few)
}

/// Whether this failed only for want of room: nothing of it was written.
pub(crate) fn is_cause_of(err: &anyhow::Error) -> bool {
    err.chain().any(|cause| {
        let io = cause.downcast_ref::<std::io::Error>();
        let database = cause.downcast_ref::<sqlx::Error>();
        io.is_some_and(|io| matches!(io.kind(), ErrorKind::StorageFull | ErrorKind::QuotaExceeded))
            || database
                .and_then(|err| err.as_database_error())
                .and_then(DatabaseError::code)
                .is_some_and(|code| FULL.contains(&&*code))
    })
}

#[cfg(test)]
mod tests {
    use sqlx::{Connection, SqliteConnection};

    use super::*;

    fn left(bytes: u64, files: Option<u64>) -> Free {
        Free { bytes, files }
    }

    #[test]
    fn refuses_before_the_last_byte_and_goes_on_with_twice_the_reserve() {
        assert!(!is_too_little(left(RESERVE_BYTES, None), false));
        assert!(is_too_little(left(RESERVE_BYTES - 1, None), false));
        assert!(is_too_little(left(RESERVE_BYTES, None), true));
        assert!(!is_too_little(left(RESERVE_BYTES * 2, None), true));
    }

    #[test]
    fn a_disk_without_room_for_files_is_full_too() {
        let bytes = RESERVE_BYTES * 100;
        assert!(is_too_little(left(bytes, Some(0)), false));
        assert!(!is_too_little(left(bytes, Some(RESERVE_FILES)), false));
    }

    #[tokio::test]
    async fn a_full_database_counts() {
        let mut db = SqliteConnection::connect(":memory:").await.unwrap();
        let fill =
            "PRAGMA max_page_count = 3; CREATE TABLE t(x); INSERT INTO t VALUES (zeroblob(99999))";
        let err = sqlx::raw_sql(fill).execute(&mut db).await.unwrap_err();
        let err = anyhow::Error::from(err).context("message send failed");
        assert!(is_cause_of(&err), "{err:?}");
    }

    #[test]
    fn only_want_of_room_counts() {
        for (kind, counts) in [
            (ErrorKind::StorageFull, true),
            (ErrorKind::QuotaExceeded, true),
            (ErrorKind::PermissionDenied, false),
        ] {
            let err = anyhow::Error::from(std::io::Error::from(kind)).context("an upload");
            assert_eq!(is_cause_of(&err), counts, "{kind:?}");
        }
    }
}
