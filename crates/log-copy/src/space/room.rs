// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What waits while the disk is full.

use std::io;
use std::time::Duration;

const AGAIN: Duration = Duration::from_millis(500);

/// A full disk gets room again, and what was written of a note until then is whole or not there.
pub(super) fn once_there_is_room(note: impl Fn() -> io::Result<()>) -> io::Result<()> {
    let mut is_told = false;
    loop {
        match note() {
            Err(err) if is_full(&err) => {
                if !std::mem::replace(&mut is_told, true) {
                    say!("log-copy: a note waits for room: {err}");
                }
                std::thread::sleep(AGAIN);
            }
            other => return other,
        }
    }
}

/// No room on the disk, or none left of one's own share.
fn is_full(err: &io::Error) -> bool {
    use io::ErrorKind::{QuotaExceeded, StorageFull};
    matches!(err.kind(), QuotaExceeded | StorageFull)
}
